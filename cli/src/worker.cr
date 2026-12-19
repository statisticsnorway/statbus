require "json"
require "log"
require "pg"
require "./config"

# Worker Architecture
#
# The Worker system operates in a single mode:
#
# Background Mode:
#   - Tasks are managed in the worker.tasks table
#   - This Crystal worker process listens for notifications
#   - Suitable for production deployment
#   - Asynchronous processing outside transaction boundaries
#
# For testing:
#   - Tests use transaction ABORT to roll back changes
#   - No special mode needed for testing
#   - Tasks are created but rolled back with the test transaction
#   - Tests must manually call worker.process_tasks() to simulate worker processing:
#     ```sql
#     -- Create test data and trigger worker tasks
#     INSERT INTO some_table VALUES (...);
#     -- Manually process tasks that would normally be handled by the worker
#     -- Do NOT use a transaction as worker.process_tasks() handles its own transactions
#     CALL worker.process_tasks();
#     -- Verify results
#     SELECT * FROM affected_table WHERE ...;
#     ```
#
# The Worker handles processing of database tasks by tracking changes
# in the underlying tables (establishment, legal_unit, enterprise, etc).
# Architecture flow:
#
# System Architecture:
# +----------------+     +-----------------+     +------------------+     +------------------+
# |  PostgreSQL DB |     |    Worker      |     |    Command       |     |    Task         |
# |  NOTIFY        | --> |    Listener    | --> |    Channel       | --> |    Processor    |
# |  worker_tasks  |     |(PG.connect_listen)|   | (bounded queue)  |     |    (fiber)      |
# +----------------+     +-----------------+     +------------------+     +------------------+
#
# Components:
# 1. PostgreSQL Tasks Table:
#    - Database stores tasks in worker.tasks table
#    - Commands: collect_changes, derive_statistical_unit, etc.
#    - Each task has typed columns for parameters
#
# 2. Worker Listener:
#    - Runs using PG.connect_listen for notifications
#    - Triggers processing when notified of new tasks
#    - Simple notification without payload
#
# 3. Command Queue:
#    - Channel-based queue for thread-safe command passing
#    - Buffers commands between listener and processor
#
# 4. Task Processor:
#    - Runs in dedicated fiber
#    - Processes tasks in batches
#    - Handles errors per task without affecting others
#    - Records task state and error messages
#
# Error Handling:
# - Task processing errors are recorded in the tasks table
# - Failed tasks don't block other tasks from processing
# - Detailed error messages are available for debugging
module Statbus
  class Worker
    # STATBUS-264. Generous enough to outlast an upgrade's read-only window by a
    # wide margin (the Norway case needed 2.4 seconds), short enough that a
    # genuinely broken database becomes a visible crash-loop within minutes
    # rather than a worker that sits forever pretending to start.
    RESET_ABANDONED_BUDGET    = 5.minutes
    RESET_ABANDONED_MAX_DELAY = 15.seconds

    @log : ::Log
    @log_backend : Log::IOBackend = Log::IOBackend.new
    @config : Config
    # Increased buffer size to prevent potential deadlocks
    @timer_queue = Channel(Time).new(8)                 # Queue for scheduled tasks. We have only 1 scheduled task as of 2025-Q1
    @last_scheduled_time : Time? = nil                  # Track the last scheduled time to avoid duplicate notifications
    @last_scheduled_check = Time.utc                    # Track when we last checked for scheduled tasks
    @queue_processors = {} of String => Channel(Symbol) # Map of queue names to processor channels with large buffer
    @queue_concurrency = {} of String => Int32          # Map of queue names to concurrency (number of workers)
    @available_queues = [] of String                    # List of available queues
    @channel_buffer_size = 8192                         # There can be a lot of task notifications for large imports, so have a sizeable queue.
    @queue_discovery_channel = Channel(Nil).new(8)      # Channel to trigger queue discovery. We have only 3 queues as of 2025-Q1
    property stop_when_idle : Bool = false                # Exit when all queues are idle (for testing)
    @shutdown = false                                   # Flag to indicate shutdown in progress
    @shutdown_complete = Channel(Bool).new(1)           # Channel to signal when shutdown is complete
    @active_fibers = [] of Fiber                        # Track active fibers for graceful shutdown
    # Pause/resume state - controlled via pg_notify('worker_control', 'pause:SECONDS') / 'resume'
    @paused = false                                     # Flag to indicate processing is paused
    @pause_until : Time? = nil                          # When the pause expires (auto-resume)
    @pause_requested_at : Time? = nil                   # When pause was requested (for actionable WARN)
    @resume_channel = Channel(Nil).new(1)               # Channel to wake paused fibers on resume
    @shutdown_channel = Channel(Nil).new                 # Closed during shutdown to wake ALL blocked fibers

    def initialize(config)
      @config = config

      # Configure logging based on environment variables
      # This will respect LOG_LEVEL env var by default
      # Store backend reference so we can close it cleanly during shutdown
      # (IOBackend defaults to AsyncDispatcher which uses a channel + fiber)
      @log_backend = Log::IOBackend.new
      Log.setup_from_env(
        default_level: ENV["VERBOSE"]? == "1" ? Log::Severity::Trace : ENV["DEBUG"]? == "1" ? Log::Severity::Debug : Log::Severity::Info,
        backend: @log_backend
      )

      @log = ::Log.for("worker")

      # Log startup information
      if ENV["VERBOSE"]? == "1"
        @log.info { "Verbose logging enabled" }
      elsif ENV["DEBUG"]? == "1"
        @log.info { "Debug logging enabled" }
      end

      # Log environment settings at debug level
      @log.debug { "Environment settings detected:" }
      @log.debug { "  VERBOSE=#{ENV["VERBOSE"]? || "0"}" }
      @log.debug { "  DEBUG=#{ENV["DEBUG"]? || "0"}" }

      # Set up signal handlers for graceful shutdown
      setup_signal_handlers
    end

    # Set up signal handlers for graceful shutdown
    private def setup_signal_handlers
      # Handle SIGINT (Ctrl+C)
      Signal::INT.trap do
        handle_shutdown_signal("SIGINT")
      end

      # Handle SIGTERM (used by container orchestrators)
      Signal::TERM.trap do
        handle_shutdown_signal("SIGTERM")
      end

      # Handle SIGHUP (terminal disconnect)
      Signal::HUP.trap do
        handle_shutdown_signal("SIGHUP")
      end
    end

    # Common handler for shutdown signals
    private def handle_shutdown_signal(signal_name : String)
      return if @shutdown # Prevent multiple shutdown sequences

      @shutdown = true
      @shutdown_channel.close rescue nil  # Broadcast to ALL blocked fibers
      @log.info { "Received #{signal_name}, initiating graceful shutdown..." }

      # Start a fiber to handle the shutdown sequence with exception handling
      spawn do
        begin
          # Give running fibers a chance to notice the shutdown flag
          sleep 0.5.seconds

          # Send shutdown message to timer queue
          @timer_queue.close rescue nil

          # Send shutdown message to queue discovery channel
          @queue_discovery_channel.close rescue nil

          # Close all queue channels to unblock fibers waiting on receive
          @queue_processors.each do |queue, channel|
            channel.close rescue nil
            @log.debug { "Closed #{queue} processor channel" }
          end

          # Wait for all tracked fibers to terminate
          shutdown_timeout = 5.seconds
          shutdown_start = Statbus.monotonic_time
          loop do
            alive = @active_fibers.reject(&.dead?)
            if alive.empty?
              @log.info { "All #{@active_fibers.size} fibers have shut down" }
              break
            end
            if (Statbus.monotonic_time - shutdown_start) > shutdown_timeout
              @log.warn { "Shutdown timeout: #{alive.size} fibers still alive" }
              break
            end
            sleep(0.1.seconds)
          end

          # Signal that shutdown is complete
          @shutdown_complete.send(true) rescue nil
          @log.info { "Shutdown complete, exiting..." }
          # Close the Log backend's AsyncDispatcher channel and wait for its
          # fiber to drain. Without this, exit() closes internal channels
          # while the dispatch fiber is still running.
          @log_backend.close
          exit(0) # Use explicit success exit code
        rescue ex
          @log.error { "Error during shutdown: #{ex.class.name} - #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
          exit(1) # Exit with error code
        end
      end

      # Wait for shutdown to complete or timeout
      begin
        select
        when @shutdown_complete.receive
          # Normal exit will happen in the shutdown fiber
        when timeout(10.seconds)
          @log.error { "Shutdown timed out after 10 seconds, forcing exit" }
          exit(1)
        end
      rescue
        # If channel is closed or other error, just exit
        exit(1)
      end
    end

    # Start the queue discovery process and initialize the first set of queues
    private def start_queue_discovery
      # Start the queue discovery processor with exception handling
      fiber = spawn do
        begin
          queue_discovery_loop
        rescue ex
          @log.error { "Unhandled exception in queue discovery fiber: #{ex.class.name} - #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
        end
      end
      @active_fibers << fiber

      # Trigger initial queue discovery
      @queue_discovery_channel.send(nil)
    end

    # Queue discovery loop that handles both initial and ongoing queue discovery
    private def queue_discovery_loop
      @log.info { "Starting queue discovery loop" }
      consecutive_errors = 0
      max_consecutive_errors = 5

      loop do
        break if @shutdown

        begin
          # Wait for discovery signal
          @queue_discovery_channel.receive

          DB.connect(@config.connection_string("worker")) do |db|
            # Get all available queues with their default concurrency from the database
            # Join with queue_registry to get concurrency settings
            queue_info = db.query_all "
              SELECT DISTINCT cr.queue, COALESCE(qr.default_concurrency, 1) as default_concurrency
              FROM worker.command_registry cr
              LEFT JOIN worker.queue_registry qr ON cr.queue = qr.queue
            ", as: {String, Int32}

            # Log discovered queues
            @log.info { "Found #{queue_info.size} queue(s): #{queue_info.map { |q, _| q }.join(", ")}" }

            # Find queues that don't have processors yet
            queue_info.each do |queue, db_concurrency|
              unless @queue_processors.has_key?(queue)
                # Environment variable overrides database default
                concurrency = @config.concurrency_for_queue(queue, db_concurrency)
                @log.info { "New queue detected: #{queue} (concurrency: #{concurrency})" }
                # Use the standardized buffer size for consistency
                new_channel = Channel(Symbol).new(@channel_buffer_size)

                # Atomic update of data structures to prevent race conditions
                @queue_processors[queue] = new_channel
                @queue_concurrency[queue] = concurrency
                @available_queues << queue

                # STRUCTURED CONCURRENCY: Fan-out/Fan-in Architecture
                # - 1 "serial" fiber walks the serial path depth-first (top-level + serial children)
                # - N "concurrent" fibers process children of concurrent parents (in parallel)
                # - Internal signaling coordinates between serial and concurrent fibers
                #
                # Flow:
                # 1. Serial fiber picks a top-level task or serial child
                # 2. If task spawns children, it enters 'waiting' state
                # 3. Serial fiber detects concurrent parent, signals concurrent fibers, then waits
                # 4. Concurrent fibers process concurrent children in parallel
                # 5. When last child completes, parent is auto-completed by DB
                # 6. Concurrent fibers signal serial fiber, which continues walking serial path
                
                # Channel for concurrent fibers to signal serial fiber when done
                children_done_channel = Channel(Nil).new(concurrency)
                # Channel for serial fiber to wake concurrent fibers when concurrent work exists
                wake_children_channel = Channel(Nil).new(concurrency)

                # Start the single serial fiber
                serial_fiber = spawn do
                  begin
                    process_queue_loop_serial(queue, new_channel, wake_children_channel, children_done_channel, concurrency)
                  rescue ex
                    @log.error { "Unhandled exception in #{queue}:serial processor fiber: #{ex.class.name} - #{ex.message}" }
                    @log.error { ex.backtrace.join("\n") }
                  end
                end
                @active_fibers << serial_fiber

                # Start N concurrent fibers
                concurrency.times do |worker_num|
                  fiber = spawn do
                    begin
                      process_queue_loop_concurrent(queue, new_channel, wake_children_channel, children_done_channel, worker_num)
                    rescue ex
                      @log.error { "Unhandled exception in #{queue}:concurrent:#{worker_num} processor fiber: #{ex.class.name} - #{ex.message}" }
                      @log.error { ex.backtrace.join("\n") }
                    end
                  end
                  @active_fibers << fiber
                end
              end
            end

            # Log current queues
            @log.debug { "Current queues: #{@available_queues.join(", ")}" }
          end

          # Reset error counter after successful execution
          consecutive_errors = 0
        rescue Channel::ClosedError
          if @shutdown
            @log.info { "Queue discovery channel closed during shutdown, exiting discovery loop" }
          else
            @log.warn { "Queue discovery channel closed unexpectedly, shutting down discovery loop" }
          end
          break
        rescue ex
          consecutive_errors += 1
          @log.error { "Error in queue discovery: #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }

          # Implement circuit breaker pattern for persistent errors
          if consecutive_errors >= max_consecutive_errors
            @log.error { "Too many consecutive errors (#{consecutive_errors}), pausing discovery loop for recovery" }
            wait_with_shutdown_check(60.seconds)      # Longer pause to allow system to recover
            consecutive_errors = 0 # Reset after recovery period
          else
            wait_with_shutdown_check(10.seconds) # Wait before retrying
          end
        end
      end

    end

    def run
      # Main worker loop with reconnection capability
      loop do
        break if @shutdown

        # Connection retry variables
        max_retries = 10
        retry_count = 0
        retry_delay = 5.seconds
        lock_id = 0

        begin
          # Wait for worker schema to be ready before starting processing
          wait_for_worker_schema

          @log.debug { "Connecting to database at #{@config.postgres_host}:#{@config.postgres_port}..." }

          # Connect to the database and acquire a global worker advisory lock
          DB.connect(@config.connection_string("worker")) do |db|
            version = db.query_one("SELECT version()", as: String)
            @log.debug { "Database connection verified: #{version}" }
            @log.debug { "Connected to database at #{@config.postgres_host}:#{@config.postgres_port}" }

            # Generate a global worker lock ID
            lock_id = db.query_one "SELECT hashtext('worker.tasks')::int % 2147483647", as: Int32
            acquired = db.query_one "SELECT pg_try_advisory_lock($1)", lock_id, as: Bool

            unless acquired
              @log.error { "Cannot start worker: Another worker is already running" }
              exit(1) # Exit with error code instead of retrying
            end

            @log.info { "Acquired global worker lock (#{lock_id})" }

            # Reset any tasks that were left in 'processing' state by a previous
            # worker instance.
            #
            # THIS RETRIES, AND IT REFUSES TO START WITHOUT IT (STATBUS-264).
            #
            # It used to run once and, on failure, log an ERROR and carry on into
            # queue discovery. That converts ANY transient condition into a
            # PERMANENT wedge: this recovery is the only thing that reclaims rows
            # left in 'processing' by a killed worker, it runs only at startup, and
            # a worker that skipped it looks completely healthy afterwards.
            #
            # It happened on Norway (STATBUS-262). The worker came up 2.4 seconds
            # before an upgrade lifted its read-only window, this call's
            # `SELECT ... FOR UPDATE` was refused, the error was logged, and four
            # derive children stayed 'processing' for a week behind a worker that
            # processed its other queues every day. Nothing surfaced it; a person
            # eventually noticed a progress bar stuck at 91%.
            #
            # So the transient case is survived by retrying, and the persistent
            # case is made LOUD by exiting: `restart: unless-stopped` turns that
            # into a visible crash-loop instead of a silent worker with its crash
            # recovery quietly skipped. A worker that cannot recover must not
            # claim to be working.
            reset_done = false
            reset_last_error = "(none)"
            reset_deadline = Statbus.monotonic_time + RESET_ABANDONED_BUDGET
            reset_delay = 1.second
            attempt = 0

            until reset_done || @shutdown
              attempt += 1
              begin
                # ── THE EXEMPTION, ARGUED AT THE LINE (STATBUS-265) ──
                #
                # This lifts the upgrade's read-only accident-guard FOR THIS ONE
                # CALL. An exemption carved into a safety guard has to justify
                # itself where it lives, so:
                #
                # WHAT THE GUARD IS FOR. During an upgrade the database default is
                # flipped read-only (ALTER DATABASE ... SET
                # default_transaction_read_only = on) so external writes FAIL
                # rather than land in a window that a rollback would discard. Its
                # purpose is that a USER must never lose work they believed done.
                #
                # WHY THIS CALL IS NOT THAT. reset_abandoned_processing_tasks()
                # writes no user data. It reclaims rows a killed worker left in
                # 'processing' and marks them 'interrupted' so they can run again.
                # It is bookkeeping about the worker's own crash, not work anyone
                # is waiting to have preserved.
                #
                # AND IT COSTS THE ROLLBACK GUARANTEE NOTHING. A rollback restores
                # the volume WHOLESALE, so these rows revert with everything else
                # whether or not this ran. There is no state here that a rollback
                # could fail to undo — which is the whole reason the exemption is
                # safe rather than merely convenient.
                #
                # WHY IT IS SCOPED, AND WHY THAT IS THE LOAD-BEARING PART. The
                # exemption is set immediately before the call and RESET
                # immediately after, in an ensure. It must NOT leak into the queue
                # processing that follows: processing tasks IS user work, exactly
                # what the guard exists to block, and a worker running tasks inside
                # the window would defeat the guard entirely while looking fine.
                # `db` here is a single DB.connect connection shared with
                # everything after this block, so an unscoped SET would do
                # precisely that.
                #
                # LATENT COUPLING (STATBUS-272): this scoping is safe ONLY BECAUSE
                # worker startup is sequential — nothing else runs on `db` between
                # the SET above and the RESET in the `ensure` below. If startup ever
                # gains CONCURRENT work on this same connection (a second fiber, a
                # parallel init step), that work would run exempted too, and the
                # guard would stop guarding while every line here still reads as if
                # it did. Two mechanisms — this exemption's safety and startup's
                # sequencing — hold each other up; if you are about to make startup
                # concurrent, this is the block that breaks first.
                #
                # VERIFIED, not reasoned, against the real guard shape (an
                # inherited ALTER DATABASE setting on a throwaway database): the
                # SET exempts and the write succeeds; RESET restores the inherited
                # `on`; and the very next write is refused again. The guard still
                # bites in the direction it keeps.
                db.exec "SET default_transaction_read_only = off"
                begin
                  reset_count = db.query_one "SELECT worker.reset_abandoned_processing_tasks()", as: Int32
                ensure
                  # RESET, never `SET ... = on`: this restores whatever the session
                  # INHERITED. Outside an upgrade that is off and this is a no-op;
                  # inside one it is on and the guard is back. Writing `on`
                  # literally would leave a worker read-only forever on a box that
                  # was never in a window.
                  db.exec "RESET default_transaction_read_only"
                end
                reset_done = true
                if reset_count > 0
                  @log.info { "Reset #{reset_count} abandoned processing tasks to interrupted state" }
                else
                  @log.debug { "No abandoned processing tasks found" }
                end
              rescue ex
                reset_last_error = ex.message || ex.class.name
                if Statbus.monotonic_time >= reset_deadline
                  break
                end
                @log.warn do
                  "Crash recovery (reset abandoned processing tasks) failed on attempt #{attempt}: " \
                  "#{reset_last_error} — retrying in #{reset_delay.total_seconds.to_i}s. " \
                  "This is expected briefly during an upgrade, whose read-only window refuses the " \
                  "SELECT ... FOR UPDATE this recovery needs."
                end
                wait_with_shutdown_check(reset_delay)
                reset_delay = {reset_delay * 2, RESET_ABANDONED_MAX_DELAY}.min
              end
            end

            unless reset_done || @shutdown
              @log.error do
                "FATAL: crash recovery (reset abandoned processing tasks) did not succeed within " \
                "#{RESET_ABANDONED_BUDGET.total_seconds.to_i}s over #{attempt} attempts. Last error: " \
                "#{reset_last_error}. REFUSING TO START: any task left in 'processing' by the previous " \
                "worker would stay there forever, and a parent waiting on it would never complete — " \
                "silently, behind a worker that otherwise looks healthy. Exiting so the restart policy " \
                "makes this visible.\n" \
                "MOST LIKELY CAUSE (STATBUS-272): this call is supposed to be EXEMPT from the " \
                "upgrade's read-only guard (SET default_transaction_read_only = off around this " \
                "call, STATBUS-265). If the error above is a read-only-transaction refusal, THE " \
                "EXEMPTION DID NOT TAKE — the SET failed, ran on the wrong connection, or was reset " \
                "early. Since the exemption is meant to override the guard regardless of WHY it is " \
                "set, a read-only refusal reaching here is a worker-side fault to chase first, not a " \
                "sign the box is legitimately read-only.\n" \
                "SECONDARY CHECK — only if the exemption looks intact and the refusal persists, " \
                "confirm whether the database is read-only for an unrelated reason:\n" \
                "  SHOW default_transaction_read_only;\n" \
                "It is deliberately read-only during an upgrade's accident-guard window (clears itself " \
                "when the upgrade finishes); while an upgrade is held in its post-failure ABORT state " \
                "awaiting an operator decision (`./sb install` resolves it); and whenever an " \
                "administrator has set it by hand for maintenance. In every one of those cases the " \
                "worker is correctly refusing to run, and it will start on its own once the database " \
                "is writable again — but note that a working exemption should already reach through " \
                "all three, so landing here still points first at the exemption itself."
              end
              exit(1)
            end

            # ── SEED THE RECURRING MAINTENANCE TASKS (STATBUS-263, STATBUS-551) ──
            #
            # A recurring command exists only while it has a pending row. Under
            # the old design each handler scheduled its own next occurrence as
            # its last statement — inside the very transaction its failure
            # rolled back — so ONE bad run erased the command's future. It
            # happened to task_cleanup on 2026-05-13: it did not fail
            # repeatedly, it failed once and was never seen again, and rune
            # accumulated 605k undeleted rows over the three silent months that
            # followed.
            #
            # Recurrence now belongs to this runner, and this is the half that
            # repairs a box already in that state: nothing pending means nothing
            # to trigger recovery, so a machine cannot climb out on its own
            # unless something seeds the row. Startup is the right place because
            # it is the one moment guaranteed to come around again.
            #
            # The seed waits out a read-only database rather than being exempt
            # from it: an upgrade starts this worker before it lifts its
            # read-only window, and the seed is ordinary work that can run a
            # minute later. See seed_recurring_tasks_when_writable.
            seed_recurring_tasks_when_writable

            # Now that we have the lock, start the queue discovery and timer checking
            start_queue_discovery

            # If --stop-when-idle, spawn a fiber that watches for all queues to drain
            if @stop_when_idle
              idle_watcher_fiber = spawn do
                # Wait for initial queue discovery and processing to begin
                wait_with_shutdown_check(2.seconds)
                idle_checks = 0
                loop do
                  break if @shutdown
                  wait_with_shutdown_check(1.second)
                  active = count_active_tasks
                  if active == 0
                    idle_checks += 1
                    if idle_checks >= 3
                      @log.info { "All queues idle for #{idle_checks}s, shutting down (stop-when-idle)" }
                      log_task_summary
                      handle_shutdown_signal("stop-when-idle")
                      break
                    end
                  else
                    idle_checks = 0
                  end
                end
              end
              @active_fibers << idle_watcher_fiber
            end

            # Start timer checking fiber with exception handling
            fiber = spawn do
              begin
                check_scheduled_tasks_loop
              rescue ex
                @log.error { "Unhandled exception in timer checking fiber: #{ex.class.name} - #{ex.message}" }
                @log.error { ex.backtrace.join("\n") }
              end
            end
            @active_fibers << fiber

            # Each queue processor will automatically start processing when created

            # Create a PG connection for listening with error handling
            begin
              PG.connect_listen(@config.connection_string("worker"), channels: ["worker_tasks", "worker_queue_change", "worker_control"], blocking: false) do |notification|
                if notification.channel == "worker_tasks"
                  # Get the queue from the notification payload
                  queue_name = notification.payload.presence

                  # If a specific queue was mentioned in the notification
                  if queue_name && @queue_processors.has_key?(queue_name)
                    @log.debug { "Received notification for specific queue: #{queue_name}" }
                    # Send only ONE :process signal - the worker processes in a loop until empty
                    # Other workers stay asleep, avoiding thundering herd problem
                    @queue_processors[queue_name].send(:process)
                  else
                    # Only if payload is empty or queue doesn't exist, notify all processors
                    @log.debug { "Received notification without specific queue, notifying all queues" }
                    @queue_processors.each do |queue, channel|
                      # Send only ONE :process signal per queue - avoids thundering herd
                      channel.send(:process)
                    end
                  end
                elsif notification.channel == "worker_queue_change"
                  # When queue change notification received, trigger queue discovery
                  @log.info { "Queue change detected, triggering queue discovery..." }
                  @queue_discovery_channel.send(nil)
                elsif notification.channel == "worker_control"
                  # Handle pause/resume commands
                  payload = notification.payload
                  if payload.starts_with?("pause:")
                    seconds = payload.split(":")[1].to_i64
                    @pause_until = Time.utc + seconds.seconds
                    @pause_requested_at = Time.utc
                    @paused = true
                    @log.info { "Worker paused for #{seconds} seconds (until #{@pause_until})" }
                  elsif payload == "resume"
                    @paused = false
                    @pause_until = nil
                    @pause_requested_at = nil
                    # Wake any fibers waiting in wait_while_paused
                    @resume_channel.send(nil) rescue nil
                    @log.info { "Worker resumed" }
                  else
                    @log.warn { "Unknown worker_control payload: #{payload}" }
                  end
                end
              end
            rescue ex : IO::EOFError | DB::ConnectionLost | DB::ConnectionRefused | Socket::ConnectError
              @log.error { "Database connection lost during notification listening: #{ex.message}" }
              @log.info { "Will attempt to reconnect..." }
              # Don't exit here - let the outer exception handler deal with reconnection
              raise ex
            rescue ex
              @log.error { "Unexpected error in notification listener: #{ex.class.name} - #{ex.message}" }
              @log.error { ex.backtrace.join("\n") }
              # Don't exit here - let the outer exception handler deal with reconnection
              raise ex
            end

            # Keep the connection open until shutdown
            until @shutdown
              begin
                select
                when @shutdown_channel.receive
                  break
                when timeout(30.seconds)
                  # Run a query to keep the connection alive
                  db.exec("SELECT 1 AS keepalive")
                  @log.debug { "Keepalive successful" }
                end
              rescue Channel::ClosedError
                break  # Shutdown in progress
              rescue ex : IO::EOFError | DB::ConnectionLost | DB::ConnectionRefused | Socket::ConnectError
                @log.error { "Database connection lost during keepalive: #{ex.message || ex.class.name}" }
                # Don't exit here - let the outer exception handler deal with reconnection
                raise ex
              rescue ex
                @log.error { "Unexpected error during keepalive: #{ex.class.name} - #{ex.message}" }
                # Don't exit here - let the outer exception handler deal with reconnection
                raise ex
              end
            end

            # Release the lock before closing
            @log.info { "Releasing global worker lock (#{lock_id})" }
            begin
              db.exec "SELECT pg_advisory_unlock($1)", lock_id
            rescue ex
              @log.warn { "Failed to release advisory lock: #{ex.message}" }
              # Continue with shutdown even if we can't release the lock
            end
          end
        rescue ex : DB::ConnectionRefused | Socket::ConnectError | IO::EOFError | DB::ConnectionLost
          if @shutdown
            @log.info { "Database connection lost during shutdown, continuing with shutdown process" }
          else
            # Stop all processing threads before retrying connection
            @log.warn { "Database connection lost, stopping all processing threads" }

            # Close all channels to unblock processing fibers
            @queue_processors.each do |queue, channel|
              channel.close rescue nil
            end

            # Wait for active fibers to terminate
            reconnect_start = Statbus.monotonic_time
            loop do
              alive = @active_fibers.reject(&.dead?)
              break if alive.empty?
              if (Statbus.monotonic_time - reconnect_start) > 3.seconds
                @log.warn { "Reconnect timeout: #{alive.size} fibers still alive" }
                break
              end
              sleep(0.1.seconds)
            end

            # Clear queue processors and fibers to prevent further processing
            @queue_processors.clear
            @available_queues.clear
            @active_fibers.clear

            # Retry connection with backoff
            retry_count += 1
            if retry_count >= max_retries
              @log.error { "Failed to connect to database after #{max_retries} attempts: #{ex.message}" }
              @log.error { "Last error: #{ex.class.name} - #{ex.message}" }
              exit(1)
            else
              @log.warn { "Database connection attempt #{retry_count}/#{max_retries} failed: #{ex.message}. Retrying in #{retry_delay.total_seconds} seconds..." }
              sleep(retry_delay)
              # Increase delay for next retry (exponential backoff with cap)
              retry_delay = {retry_delay * 1.5, 60.seconds}.min
            end
          end
        rescue ex
          @log.error { "Unexpected error in main worker loop: #{ex.class.name} - #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
          if !@shutdown
            @log.info { "Attempting to restart worker in 10 seconds..." }
            sleep(10.seconds)
            # The outer loop will retry
          end
        end
      end
    end

    # Helper method to notify appropriate processors
    private def notify_processors(queue : String?)
      if queue && @queue_processors.has_key?(queue)
        @log.debug { "Notifying specific queue processor: #{queue}" }
        @queue_processors[queue].send(:process)
      else
        # Notify all queue processors if queue is unknown
        @log.debug { "Notifying all queue processors" }
        @queue_processors.each do |q, channel|
          channel.send(:process)
        end
      end
    end

    # Continuously check for scheduled tasks
    private def check_scheduled_tasks_loop
      consecutive_errors = 0
      max_consecutive_errors = 5
      last_processed_time : Time? = nil

      loop do
        break if @shutdown

        begin
          # Find the next scheduled task
          next_scheduled, queue = find_next_scheduled_task

          if next_scheduled.nil?
            # No scheduled tasks, wait for a while but check for shutdown frequently
            wait_with_shutdown_check(60.seconds)
            next
          end

          # Skip if we've already processed this exact scheduled time
          if last_processed_time == next_scheduled
            wait_with_shutdown_check(60.seconds) # Wait before checking again
            next
          end

          # Calculate time until next task
          now = Time.utc
          time_until_next = next_scheduled - now

          if time_until_next.total_seconds <= 0
            # Task is due now or overdue
            @log.debug { "Task overdue for queue #{queue || "unknown"}, processing now" }
            notify_processors(queue)
            last_processed_time = next_scheduled # Remember we processed this time
            wait_with_shutdown_check(1.seconds)  # Prevent tight loop
            next
          end

          # Wait for the scheduled time or until interrupted
          @log.debug { "Next scheduled task at #{next_scheduled} for queue #{queue || "unknown"}, waiting #{time_until_next.total_seconds.round(2)} seconds" }

          # Use a timeout to wait for either a new scheduled task or the current one to be due
          begin
            select
            when new_time = @timer_queue.receive
              # A new scheduled task was found with an earlier time, restart the loop
              if new_time < next_scheduled
                @log.debug { "Timer interrupted by earlier scheduled task: #{new_time}" }
                # Don't set last_processed_time here as we're just restarting the loop
              else
                @log.debug { "Received notification for task at #{new_time}, but keeping current schedule for #{next_scheduled}" }
              end
            when timeout(time_until_next)
              # Time to process the scheduled task
              @log.debug { "Timer expired, processing scheduled tasks for queue #{queue || "unknown"}" }
              notify_processors(queue)
              last_processed_time = next_scheduled # Remember we processed this time
            end
          rescue ex : Channel::ClosedError
            # Handle channel closed during select
            raise ex
          end

          # Reset error counter after successful execution
          consecutive_errors = 0
        rescue Channel::ClosedError
          if @shutdown
            @log.info { "Timer channel closed during shutdown, exiting timer loop" }
          else
            @log.warn { "Timer channel closed unexpectedly, shutting down timer loop" }
          end
          break
        rescue ex
          consecutive_errors += 1
          @log.error { "Error in scheduled task checker: #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }

          # Implement circuit breaker pattern for persistent errors
          if consecutive_errors >= max_consecutive_errors
            @log.error { "Too many consecutive errors (#{consecutive_errors}), pausing timer loop for recovery" }
            wait_with_shutdown_check(60.seconds) # Longer pause to allow system to recover
            consecutive_errors = 0               # Reset after recovery period
          else
            wait_with_shutdown_check(10.seconds) # Wait a bit before retrying
          end
        end
      end

    end

    # SQLSTATE 25006 read_only_sql_transaction: the database refused a write
    # because default_transaction_read_only is on.
    READ_ONLY_SQL_TRANSACTION = "25006"
    RECURRING_SEED_RETRY      = 5.seconds

    # Seeds the recurring maintenance tasks (worker.seed_recurring_tasks) once
    # the database accepts writes, in its own fiber so startup and queue
    # processing do not wait for it.
    #
    # An upgrade sets ALTER DATABASE ... default_transaction_read_only = on and
    # starts this worker before it lifts the setting (STATBUS-551: rc.02 LXD run
    # 41108121046, worker up 18:43:52, writes unblocked 18:43:56). While the
    # database is read-only the seed logs one INFO line and retries every
    # RECURRING_SEED_RETRY on a fresh connection: a session takes its
    # default_transaction_read_only from the database setting when it connects,
    # so only a new connection sees the window lifted. It stops on success, on
    # shutdown, or on any other error, which is logged as an ERROR because the
    # repair then did not happen.
    #
    # Only genuinely absent rows are seeded and reported (WARN), so a healthy
    # box says nothing and a box that had lost a recurring row names the repair.
    private def seed_recurring_tasks_when_writable
      fiber = spawn do
        waiting_logged = false
        until @shutdown
          begin
            seeded = DB.connect(@config.connection_string("worker")) do |db|
              db.query_all "SELECT command FROM worker.seed_recurring_tasks() WHERE task_id IS NOT NULL", as: String
            end
            if waiting_logged
              @log.info { "Database is writable again; recurring maintenance tasks checked." }
            end
            unless seeded.empty?
              @log.warn do
                "Seeded missing recurring maintenance task(s): #{seeded.join(", ")}. " \
                "A recurring command with no pending row cannot run again on its own, so it had " \
                "stopped recurring entirely — most likely a handler that failed before it could " \
                "reschedule itself (the pre-STATBUS-263 design). Cleanup resumes from now; a long " \
                "gap means a correspondingly large first batch."
              end
            end
            break
          rescue ex : PQ::PQError
            if ex.field_message(:code) == READ_ONLY_SQL_TRANSACTION
              unless waiting_logged
                @log.info { "Database is read-only (an upgrade in progress); recurring maintenance tasks will be checked once it accepts writes." }
                waiting_logged = true
              end
              wait_with_shutdown_check(RECURRING_SEED_RETRY)
            else
              @log.error { "Failed to seed recurring maintenance tasks: #{ex.message}. Maintenance may not recur until the next worker start." }
              break
            end
          rescue ex
            @log.error { "Failed to seed recurring maintenance tasks: #{ex.message}. Maintenance may not recur until the next worker start." }
            break
          end
        end
      end
      @active_fibers << fiber
    end

    # Helper method to wait while checking for shutdown
    private def wait_with_shutdown_check(duration : Time::Span)
      return if @shutdown
      select
      when @shutdown_channel.receive
        # Shutdown signaled
      when timeout(duration)
        # Duration expired normally
      end
    rescue Channel::ClosedError
      # Shutdown in progress (channel already closed)
    end

    # Wait while worker is paused, with support for:
    # - Immediate wake on resume notification (via @resume_channel)
    # - Auto-resume after timeout expires
    # - Respects shutdown signal
    private def wait_while_paused
      return unless @paused

      loop do
        return if @shutdown
        return unless @paused

        remaining = if pause_until = @pause_until
          pause_until - Time.utc
        else
          30.seconds  # Fallback check interval if no timeout set
        end

        if remaining.total_seconds <= 0
          # Auto-resume after timeout - log WARN with actionable info
          duration = if @pause_until && @pause_requested_at
            (@pause_until.not_nil! - @pause_requested_at.not_nil!).total_seconds.to_i
          else
            0
          end
          @log.warn { "Worker auto-resumed after #{duration}s timeout. Pause was requested at #{@pause_requested_at}. Check if a test failed to call worker.resume()." }
          @paused = false
          @pause_until = nil
          @pause_requested_at = nil
          return
        end

        begin
          select
          when @resume_channel.receive
            # Resumed via notification - state already updated by notification handler
            return
          when timeout(remaining)
            # Timeout expired - will check and auto-resume on next iteration
          end
        rescue Channel::ClosedError
          return  # Shutdown in progress
        end
      end
    end

    # Wait for worker schema, tables, and types to be ready
    private def wait_for_worker_schema
      @log.info { "Checking for worker schema and tables..." }

      loop do
        schema_exists = false
        tables_exist = false
        types_exist = false

        begin
          DB.connect(@config.connection_string("worker")) do |db|
            # Check if worker schema exists
            schema_exists = db.query_one? "SELECT EXISTS (
                                           SELECT FROM pg_namespace
                                           WHERE nspname = 'worker'
                                         )", as: Bool

            if schema_exists
              # Check if worker tables exist
              tables_exist = db.query_one? "SELECT EXISTS (
                                           SELECT FROM pg_tables
                                           WHERE schemaname = 'worker' AND tablename = 'tasks'
                                         )", as: Bool

              # Check if worker types exist (created by later migrations)
              types_exist = db.query_one? "SELECT EXISTS (
                                           SELECT FROM pg_type AS t
                                           JOIN pg_namespace AS n ON t.typnamespace = n.oid
                                           WHERE n.nspname = 'worker' AND t.typname = 'process_mode'
                                         )", as: Bool
            end
          end

          if schema_exists && tables_exist && types_exist
            @log.info { "Worker schema and tables are ready" }
            return
          else
            if !schema_exists
              @log.info { "Worker schema doesn't exist yet. Waiting for migrations to run..." }
            elsif !tables_exist
              @log.info { "Worker schema exists but tables don't exist yet. Waiting for migrations to run..." }
            elsif !types_exist
              @log.info { "Worker schema exists but types not yet created. Waiting for migrations to run..." }
            end
            sleep(5.seconds)
          end
        rescue ex
          @log.error { "Error checking for worker schema: #{ex.message}" }
          sleep(5.seconds)
        end
      end
    end

    # Find the next scheduled task
    private def find_next_scheduled_task : {Time?, String?}
      DB.connect(@config.connection_string("worker")) do |db|
        result = db.query_one? "SELECT
                                 MIN(t.scheduled_at) AS next_scheduled_at,
                                 cr.queue
                               FROM worker.tasks t
                               JOIN worker.command_registry cr ON t.command = cr.command
                               WHERE t.state IN ('interrupted', 'pending')
                                 AND t.scheduled_at IS NOT NULL
                                 AND t.scheduled_at > now()
                               GROUP BY cr.queue
                               ORDER BY next_scheduled_at
                               LIMIT 1",
          as: {Time?, String?}

        return result || {nil, nil}
      end
    rescue DB::ConnectionRefused | Socket::ConnectError
      @log.error { "Database connection failed while checking scheduled tasks" }
      sleep(5.seconds) # Wait before retrying
      return {nil, nil}
    rescue ex
      @log.error { "Error finding next scheduled task: #{ex.message}" }
      @log.error { ex.backtrace.join("\n") }
      return {nil, nil}
    end

    # SERIAL FIBER: Walks the serial path depth-first (top-level tasks + serial children)
    # When concurrent work exists, signals concurrent fibers and waits
    private def process_queue_loop_serial(
      queue : String,
      channel : Channel(Symbol),
      wake_children_channel : Channel(Nil),
      children_done_channel : Channel(Nil),
      num_children : Int32
    )
      worker_id = "#{queue}:serial"
      @log.info { "Starting SERIAL processing fiber for #{worker_id}" }

      # Create a channel for communication between receiver and processor fibers
      process_signal = Channel(Bool).new(1)

      # Flag to track if processing is needed
      processing_needed = false
      # Flag to track if currently processing
      currently_processing = false
      # Flag to track if shutdown was requested
      shutdown_requested = false

      # Start a fiber to handle receiving messages with exception handling
      receiver_fiber = spawn do
        begin
          loop do
            break if @shutdown || shutdown_requested

            begin
              command = channel.receive

              case command
              when :process
                if currently_processing
                  # If already processing, just set the flag for another round
                  processing_needed = true
                else
                  # Signal the processor fiber to start processing
                  process_signal.send(true) rescue nil
                end
              when :shutdown
                @log.info { "Received shutdown command for #{worker_id} process loop" }
                shutdown_requested = true
                # Signal the processor fiber to exit
                process_signal.send(true) rescue nil
                break
              end
            rescue Channel::ClosedError
              if @shutdown
                @log.info { "Queue channel closed during shutdown, exiting #{worker_id} receiver loop" }
              else
                @log.warn { "Queue channel closed unexpectedly, shutting down #{worker_id} receiver loop" }
              end
              shutdown_requested = true
              # Signal the processor fiber to exit
              process_signal.send(true) rescue nil
              break
            rescue ex
              @log.error { "Error in #{worker_id} receiver loop: #{ex.message}" }
              @log.error { ex.backtrace.join("\n") }
              wait_with_shutdown_check(1.seconds)
            end
          end

        rescue ex
          @log.error { "Unhandled exception in #{worker_id} receiver fiber: #{ex.class.name} - #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
        end
      end
      @active_fibers << receiver_fiber

      # Process tasks immediately upon starting - drain the queue
      @log.debug { "Initial processing for #{worker_id}" }
      loop do
        break if @shutdown || shutdown_requested
        tasks_done = process_tasks(queue, mode: "serial")
        if tasks_done == 0
          # No top-level tasks found - either queue empty or waiting for children
          # Check if there's a waiting parent (children need processing)
          if has_waiting_parent?(queue)
            @log.debug { "#{worker_id}: Waiting parent detected, waking concurrent fibers" }
            # Wake all concurrent fibers
            num_children.times { wake_children_channel.send(nil) rescue nil }
            # Wait for children to signal they're done (with shutdown check)
            @log.debug { "#{worker_id}: Waiting for concurrent fibers to complete" }
            received = 0
            begin
              while received < num_children && !@shutdown
                select
                when children_done_channel.receive
                  received += 1
                when @shutdown_channel.receive
                  break
                end
              end
            rescue Channel::ClosedError
              # Shutdown in progress
            end
            @log.debug { "#{worker_id}: All concurrent fibers signaled done, continuing" }
            # Safety net: children found nothing — rescue stuck parent if all children are done
            rescue_stuck_waiting_parent(queue) unless @shutdown
            # Loop again to pick up the next task (possibly a continuation)
          else
            break  # No tasks, no waiting parent - queue is empty
          end
        end
      end

      # Check for new scheduled tasks after initial processing, but only once at startup
      check_for_new_scheduled_tasks

      # Main processor loop
      loop do
        break if @shutdown || shutdown_requested

        # Check if worker is paused - wait until resumed or timeout
        wait_while_paused
        break if @shutdown || shutdown_requested  # Re-check after potential long wait

        begin
          # Set processing flag
          currently_processing = true
          processing_needed = false

          # Process tasks in a loop until queue is empty or waiting for children
          @log.debug { "Processing tasks for #{worker_id}" }
          loop do
            break if @shutdown || shutdown_requested
            tasks_done = process_tasks(queue, mode: "serial")
            if tasks_done == 0
              # No top-level tasks found - either queue empty or waiting for children
              if has_waiting_parent?(queue)
                @log.debug { "#{worker_id}: Waiting parent detected, waking concurrent fibers" }
                # Wake all concurrent fibers
                num_children.times { wake_children_channel.send(nil) rescue nil }
                # Wait for children to signal they're done (with shutdown check)
                @log.debug { "#{worker_id}: Waiting for concurrent fibers to complete" }
                received = 0
                begin
                  while received < num_children && !@shutdown
                    select
                    when children_done_channel.receive
                      received += 1
                    when @shutdown_channel.receive
                      break
                    end
                  end
                rescue Channel::ClosedError
                  # Shutdown in progress
                end
                @log.debug { "#{worker_id}: All concurrent fibers signaled done, continuing" }
                # Safety net: children found nothing — rescue stuck parent if all children are done
                rescue_stuck_waiting_parent(queue) unless @shutdown
                # Continue the loop to pick up next task
              else
                break  # Queue is empty
              end
            end
          end

          # Only check for scheduled tasks when processing due to a notification
          # This prevents the feedback loop where every process triggers more processes
          if queue == "maintenance" # Only maintenance queue handles scheduled tasks
            check_for_new_scheduled_tasks
          end

          # Clear processing flag
          currently_processing = false

          # If more notifications arrived during processing, process again
          if processing_needed
            processing_needed = false
            next
          end

          # Wait for next signal
          process_signal.receive
        rescue Channel::ClosedError
          if @shutdown || shutdown_requested
            @log.info { "Process signal channel closed during shutdown, exiting #{worker_id} process loop" }
          else
            @log.warn { "Process signal channel closed unexpectedly, shutting down #{worker_id} process loop" }
          end
          break
        rescue ex
          @log.error { "Error in #{worker_id} processor loop: #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
          wait_with_shutdown_check(1.seconds) # Prevent tight loop on error while checking for shutdown
        end
      end

      # Close the process signal channel
      process_signal.close rescue nil
    end

    # CONCURRENT FIBER: Processes children of concurrent waiting parents
    # Waits for signal from serial fiber, processes concurrent children, then signals done
    private def process_queue_loop_concurrent(
      queue : String,
      channel : Channel(Symbol),
      wake_children_channel : Channel(Nil),
      children_done_channel : Channel(Nil),
      worker_num : Int32
    )
      worker_id = "#{queue}:concurrent:#{worker_num}"
      @log.info { "Starting CONCURRENT processing fiber for #{worker_id}" }

      shutdown_requested = false

      # Main processor loop - wait for wake signal from serial fiber
      loop do
        break if @shutdown || shutdown_requested

        begin
          # Wait for serial fiber to wake us (or check for shutdown periodically)
          select
          when wake_children_channel.receive
            @log.debug { "#{worker_id}: Woken by serial fiber, processing concurrent children" }
          when @shutdown_channel.receive
            break
          end

          break if @shutdown || shutdown_requested

          # Check if worker is paused - wait until resumed or timeout
          wait_while_paused
          break if @shutdown || shutdown_requested

          # Process child tasks until none left
          loop do
            break if @shutdown || shutdown_requested
            tasks_done = process_tasks(queue, mode: "concurrent")
            break if tasks_done == 0  # No more children to process
          end

          # Signal serial fiber that we're done
          @log.debug { "#{worker_id}: Done processing, signaling serial fiber" }
          children_done_channel.send(nil) rescue nil

        rescue Channel::ClosedError
          if @shutdown
            @log.info { "Wake channel closed during shutdown, exiting #{worker_id}" }
          else
            @log.warn { "Wake channel closed unexpectedly, shutting down #{worker_id}" }
          end
          break
        rescue ex
          @log.error { "Error in #{worker_id} processor loop: #{ex.message}" }
          @log.error { ex.backtrace.join("\n") }
          # Still signal done to prevent serial fiber from hanging
          children_done_channel.send(nil) rescue nil
          wait_with_shutdown_check(1.seconds)
        end
      end

    end

    # Count tasks that are still active (pending, processing, or waiting)
    # Excludes tasks scheduled for the future since they aren't actionable now
    private def count_active_tasks : Int32
      DB.connect(@config.connection_string("worker")) do |db|
        db.query_one("SELECT count(*)::int FROM worker.tasks WHERE state IN ('interrupted', 'pending', 'processing', 'waiting') AND (scheduled_at IS NULL OR scheduled_at <= now())", as: Int32)
      end
    rescue ex
      @log.debug { "Error counting active tasks: #{ex.message}" }
      -1 # On error, assume tasks exist (prevent premature shutdown)
    end

    # Log a summary of task states grouped by queue
    private def log_task_summary
      @log.info { "Task summary:" }
      DB.connect(@config.connection_string("worker")) do |db|
        sql = <<-SQL
          SELECT cr.queue, t.state::text, count(*)::int
          FROM worker.tasks t
          JOIN worker.command_registry cr ON cr.command = t.command
          GROUP BY cr.queue, t.state
          ORDER BY cr.queue, t.state
        SQL
        results = db.query_all(sql, as: {String, String, Int32})
        results.each do |queue, state, count|
          @log.info { "  #{queue}: #{state} = #{count}" }
        end
      end
    rescue ex
      @log.error { "Failed to generate task summary: #{ex.message}" }
    end

    # Check if there's a waiting parent task for the given queue
    private def has_waiting_parent?(queue : String) : Bool
      DB.connect(@config.connection_string("worker")) do |db|
        result = db.query_one? "SELECT EXISTS (
          SELECT 1 FROM worker.tasks t
          JOIN worker.command_registry cr ON t.command = cr.command
          WHERE t.state = 'waiting'::worker.task_state
            AND cr.queue = $1
        )", queue, as: Bool
        result || false
      end
    rescue ex
      @log.error { "Error checking for waiting parent: #{ex.message}" }
      false
    end

    # Safety net: rescue a stuck waiting parent when all children are done
    # but no fiber completed the parent (defense-in-depth for fiber concurrency).
    # Delegates to SQL function which uses complete_parent_if_ready for
    # after_procedure and recursive bubbling.
    private def rescue_stuck_waiting_parent(queue : String)
      DB.connect(@config.connection_string("worker")) do |db|
        result = db.query_one?("SELECT worker.rescue_stuck_waiting_parent($1)", queue, as: Int64?)
        if result
          @log.info { "Rescued stuck waiting parent task #{result} for queue: #{queue}" }
        end
      end
    rescue ex
      @log.debug { "Error rescuing stuck parent: #{ex.message}" }
    end

    # Track when we last checked for scheduled tasks to avoid redundant checks
    @last_scheduled_check = Time.utc

    # Check if any new scheduled tasks have been added
    private def check_for_new_scheduled_tasks
      # Only check for new scheduled tasks at most once per minute
      # This prevents excessive database queries
      now = Time.utc
      if (now - @last_scheduled_check).total_seconds < 60
        return
      end

      @last_scheduled_check = now
      next_scheduled, queue = find_next_scheduled_task

      # Only notify if we have a scheduled task and it's different from the last one we saw
      if next_scheduled && next_scheduled != @last_scheduled_time
        @log.debug { "New scheduled time detected: #{next_scheduled} (previous: #{@last_scheduled_time || "none"})" }
        @last_scheduled_time = next_scheduled

        # Notify the timer checker about the new task
        @timer_queue.send(next_scheduled)

        # We don't need to notify processors here - the timer will do that when the time comes
        # This prevents the feedback loop of continuous processing
      end
    end

    # Process pending tasks for a specific queue
    # Returns the number of tasks processed (0 means queue is empty)
    # mode: nil (backward compatible), "serial" (serial fiber), or "concurrent" (concurrent fiber)
    private def process_tasks(queue : String, mode : String? = nil) : Int32
      start_time = Statbus.monotonic_time
      consecutive_errors = 0
      max_consecutive_errors = 3
      tasks_processed = 0
      yielded_to_migrate = false

      begin
        # Use a connection pool or reuse connection if possible
        DB.connect(@config.connection_string("worker")) do |db|
          # Call worker.process_tasks() procedure
          # The p_queue parameter ensures we only process tasks for this specific queue
          # The p_mode parameter controls structured concurrency behavior:
          #   - NULL: backward compatible, picks children if waiting parent exists, else top-level
          #   - 'serial': walks serial path (serial children + top-level), exits if concurrent work exists
          #   - 'concurrent': picks concurrent children only, exits if no concurrent parent
          # Note: worker.process_tasks() handles its own transactions internally
          mode_desc = mode ? " (mode: #{mode})" : ""
          @log.debug { "Executing worker.process_tasks for queue: #{queue}#{mode_desc}" }

          # Get the current timestamp before processing tasks
          current_timestamp = db.query_one "SELECT clock_timestamp()", as: Time

          # Execute the CALL statement with optional mode parameter
          if mode
            db.exec "CALL worker.process_tasks(p_queue => $1, p_batch_size => $2, p_mode => $3::worker.process_mode)", queue, 10, mode
          else
            db.exec "CALL worker.process_tasks(p_queue => $1, p_batch_size => $2)", queue, 10
          end
          # worker.process_tasks sets this session setting when it returned because ./sb migrate up
          # holds or awaits the migrate_up advisory lock (see the procedure's claim).
          yielded_to_migrate = db.query_one("SELECT current_setting('worker.yielded_to_migrate', true) = 'true'", as: Bool?) || false

          # Then execute the SELECT statement to get results
          # Using the timestamp from before processing to find recently processed tasks
          # SQL computes log_level and message - Crystal just dispatches to logger
          # FAIL-FAST: state CASE has no ELSE - new states produce NULL → Crystal crashes on non-nil String
          results = db.query_all "SELECT
                                    CASE state
                                      WHEN 'failed' THEN 'error'
                                      WHEN 'completed' THEN 'debug'
                                      WHEN 'waiting' THEN 'debug'
                                    END AS log_level,
                                    format('Task %s (%s) %s %sms%s',
                                      t.id, t.command,
                                      CASE state
                                        WHEN 'completed' THEN 'completed in'
                                        WHEN 'waiting' THEN 'spawned children after'
                                        WHEN 'failed' THEN 'failed after'
                                      END,
                                      round(process_duration_ms, 2),
                                      CASE WHEN error IS NOT NULL THEN ': ' || error ELSE '' END
                                    ) AS message
                                  FROM worker.tasks AS t
                                  JOIN worker.command_registry AS cr ON t.command = cr.command
                                  WHERE process_stop_at >= $2
                                  AND (cr.queue = $1 OR $1 IS NULL)
                                  ORDER BY process_stop_at ASC",
            queue, current_timestamp,
            as: {String, String}

          tasks_processed = results.size

          # ── SCHEDULE THE NEXT MAINTENANCE OCCURRENCE (STATBUS-263) ──
          #
          # WHAT MUST SURVIVE A FAILURE CANNOT LIVE INSIDE THE THING THAT FAILS.
          #
          # This runs in its OWN statement, outside the transaction that
          # worker.process_tasks manages internally, and that separation is the
          # entire fix. A handler that schedules itself puts the enqueue inside
          # the transaction its own exception rolls back, so the failing run
          # deletes its own future — and in-procedure there is no way out of it,
          # because catching without re-raising throws the failure away instead
          # and PostgreSQL has no autonomous transaction.
          #
          # DECOUPLED FROM OUTCOME, DELIBERATELY: completed and failed schedule
          # the next occurrence alike. A RESULT DECIDES WHETHER WE ALARM, NEVER
          # WHETHER WE RUN AGAIN. A daily task that keeps failing must keep
          # coming back to keep saying so; one that goes quiet is the more
          # dangerous failure, and the one that actually happened.
          #
          # Alarming on a persistently failing recurring task is deliberately
          # NOT here — that belongs to the stuck/failing-task detector family
          # (STATBUS-267), built knowing about this. This half restores
          # recurrence; that half restores the voice.
          begin
            rescheduled = db.query_all "SELECT command FROM worker.schedule_recurring_after($1) WHERE task_id IS NOT NULL",
              current_timestamp, as: String
            rescheduled.each do |cmd|
              @log.debug { "Scheduled next occurrence of recurring command: #{cmd}" }
            end
          rescue ex
            # Never fatal to a processing batch — the tasks themselves ran and
            # their results stand. Startup seeding is the backstop that puts
            # recurrence back if this keeps failing.
            @log.error { "Failed to schedule next maintenance occurrence: #{ex.message}. Recurrence will be restored at the next worker start." }
          end

          if results.empty?
            @log.debug { "No tasks to process for queue: #{queue}" }
          else
            failed_count = 0
            results.each do |log_level, message|
              case log_level
              when "debug"
                @log.debug { message }
              when "error"
                failed_count += 1
                @log.error { message }
              else
                raise "Unexpected log_level '#{log_level}' - update SQL CASE to handle new task state"
              end
            end

            if failed_count > 0
              @log.info { "Processed #{results.size} tasks, #{failed_count} failed for queue: #{queue}" }
            else
              @log.info { "Processed #{results.size} tasks for queue: #{queue}" }
            end
          end

          # Reset error counter after successful execution
          consecutive_errors = 0
        end
      rescue DB::ConnectionRefused | Socket::ConnectError
        consecutive_errors += 1
        @log.error { "Database connection failed while processing tasks for queue: #{queue}" }

        # Implement circuit breaker pattern
        if consecutive_errors >= max_consecutive_errors
          @log.error { "Too many consecutive connection errors (#{consecutive_errors}), pausing queue processor" }
          wait_with_shutdown_check(30.seconds)      # Longer pause to allow database to recover
          consecutive_errors = 0 # Reset after recovery period
        else
          wait_with_shutdown_check(5.seconds) # Wait before retrying
        end
      rescue ex
        consecutive_errors += 1
        @log.error { "Error processing tasks for queue #{queue}: #{ex.message}" }
        @log.error { ex.backtrace.join("\n") }

        # Implement circuit breaker pattern
        if consecutive_errors >= max_consecutive_errors
          @log.error { "Too many consecutive errors (#{consecutive_errors}), pausing queue processor" }
          wait_with_shutdown_check(30.seconds)      # Longer pause to allow system to recover
          consecutive_errors = 0 # Reset after recovery period
        else
          wait_with_shutdown_check(5.seconds) # Wait before retrying
        end
      ensure
        duration_ms = (Statbus.monotonic_time - start_time).total_milliseconds.to_i
        @log.debug { "Task processing for queue #{queue} completed in #{duration_ms}ms" }
      end

      # The task connection is closed, so this worker holds no turn. Wait for migrate up's turn to
      # end and claim again: the queue's pending work is unchanged and no notification will announce
      # the end of a migration.
      if yielded_to_migrate && !@shutdown
        wait_for_migrate_turn(queue)
        return tasks_processed + process_tasks(queue, mode)
      end

      tasks_processed
    end

    # Blocks until ./sb migrate up has released the advisory lock hashtext('migrate_up'), which it
    # holds exclusively while migrations run (cli/internal/migrate acquireAdvisoryLock). A shared
    # request is granted the moment the exclusive holder commits, closes or dies, so there is no
    # timer: a crashed migrate releases the lock with its connection. The shared lock is released at
    # once; worker.process_tasks takes its own per task.
    private def wait_for_migrate_turn(queue : String)
      @log.info { "Queue #{queue} waits while ./sb migrate up runs" }
      DB.connect(@config.connection_string("worker")) do |db|
        db.exec "SELECT pg_advisory_lock_shared(hashtext('migrate_up'))"
        db.exec "SELECT pg_advisory_unlock_shared(hashtext('migrate_up'))"
        # A migration's psql session holds hashtext('migrate_sql') until it ends, also when the
        # ./sb that started it was killed (cli/internal/migrate runPsqlFile).
        db.exec "SELECT pg_advisory_lock_shared(hashtext('migrate_sql'))"
        db.exec "SELECT pg_advisory_unlock_shared(hashtext('migrate_sql'))"
      end
      @log.info { "Queue #{queue} resumes: ./sb migrate up has finished" }
    rescue ex
      # A lost connection (database restart) ends the wait; the next call reconnects and asks again.
      @log.error { "Waiting for ./sb migrate up failed for queue #{queue}: #{ex.message}" }
      wait_with_shutdown_check(5.seconds)
    end
  end
end

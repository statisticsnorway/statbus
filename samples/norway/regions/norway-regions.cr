# Run with
#     crystal norway-regions.cr --year=2024
require "http/client"
require "csv"
require "option_parser"

enum FileType
  Fylker
  Kommuner
  Spesialkoder
end

struct FileData
  property url : String
  property file_type : FileType

  def initialize(@url : String, @file_type : FileType)
  end
end

def download_file_if_not_exist(url : String, filepath : Path) : Path
  return filepath if File.exists?(filepath)
  puts "Downloading #{url} to #{filepath}"
  HTTP::Client.get(url) do |response|
    File.open(filepath, "w") do |file|
      # Instead of using IO#copy, then iterate over each line,
      # to ensure that the encoding of the response (latin-1)
      # is changed to UTF-8 (the default for a new file.).
      response.body_io.each_line do |line|
        file.puts line
      end
    end
  end

  filepath
rescue ex
  raise "Failed to download or save file: #{ex.message}"
end

def print_file_head(filepath : String)
  puts "Head of the file #{filepath}:"
  File.open(filepath) do |file|
    10.times do
      line = file.gets
      break unless line
      puts line
    end
  end
rescue ex
  puts "Error opening file #{filepath} for head printing: #{ex.message}"
end

# The kind of a Norwegian region code (public.region_kind, 5necw2), by whether it can go on a map:
# 99 and 99.99 Uoppgitt mark no region (missing). Of SSB's regional special codes (KLASS 4), 21
# Svalbard and 22 Jan Mayen are land with places a map shows (regular, beside the counties); 23
# the continental shelf, 24 air space, 25 abroad, 26 sea areas, 27 the dependencies (three places
# far apart under one code) and 28 Ekstrafylke (a constructed accounting group of 21, 23 and 25)
# are no place on a map (auxiliary). Every other code is a county or municipality (regular).
def region_kind(path : String) : String
  top = path.split('.').first
  return "missing" if top == "99"
  return "auxiliary" if ["23", "24", "25", "26", "27", "28"].includes?(top)
  "regular"
end

def process_csv(filepath : Path, file_type : FileType, csv_builder : CSV::Builder)
  puts "Processing #{filepath}"
  file_content = File.read(filepath)
  csv_content = CSV.parse(file_content, ';')

  csv_content.each_with_index do |row, index|
    next if index == 0 # Skip header

    if row.size < 4
      puts "Skipping invalid record in file #{filepath} on line #{index + 1}: #{row}"
      next
    end

    data = case file_type
           when FileType::Fylker
             [row[0], row[3]]
           when FileType::Kommuner
             [row[0].insert(2, '.'), row[3]]
           when FileType::Spesialkoder
             begin
               path = row[0]
               if path.size == 4
                 path = path.insert(2, '.')
               end
               name = row[3]
               [path, name]
             end
           else
             raise "Unknown file type for file #{filepath}"
           end

    csv_builder.row(data + [region_kind(data[0])])
  end
rescue ex
  puts "Error processing file #{filepath}: #{ex.message}"
end

selected_year = 2024 # Default year
files_by_year = {
  2023 => [
    FileData.new(url: "https://data.ssb.no/api/klass/v1/versions/2108.csv?language=nb", file_type: FileType::Fylker),
    FileData.new(url: "https://data.ssb.no/api/klass/v1/versions/1847.csv?language=nb", file_type: FileType::Kommuner),
    FileData.new(url: "https://data.ssb.no/api/klass/v1/versions/480.csv?language=nb", file_type: FileType::Spesialkoder),
  ],
  2024 => [
    FileData.new(url: "https://data.ssb.no/api/klass/v1//versions/1709.csv?language=nb", file_type: FileType::Fylker),
    FileData.new(url: "https://data.ssb.no/api/klass/v1//versions/1710.csv?language=nb", file_type: FileType::Kommuner),
    FileData.new(url: "https://data.ssb.no/api/klass/v1/versions/480.csv?language=nb", file_type: FileType::Spesialkoder),
  ],
}

begin
  option_parser = OptionParser.new do |parser|
    parser.banner = "Usage: norway-regions.cr [arguments]"
    parser.on("-y YEAR", "--year=YEAR", "Select year for processing") do |year|
      selected_year = year.to_i
      unless files_by_year.has_key?(selected_year)
        puts "Data for year #{selected_year} is not available."
        puts parser
        exit 1
      end
    end
  end
  begin
    option_parser.parse
  rescue ex
    puts ex.message
    puts option_parser
    exit 1
  end
end

files = files_by_year[selected_year]
temp_dir = Dir.tempdir

csv_data = CSV.build do |csv_builder|
  csv_builder.row(["path", "name", "kind"])
  files.each do |f|
    filename = f.url.split('/').last.split('?').first
    filepath = Path.new(File.join(temp_dir, filename))

    downloaded_filename = download_file_if_not_exist(f.url, filepath)
    begin
      process_csv(downloaded_filename, f.file_type, csv_builder)
    rescue ex
      puts "Error during CSV processing: #{ex.message}"
    end
  end
end

File.write("norway-regions-#{selected_year}.csv", csv_data)

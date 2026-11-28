# Browser checks (Playwright)

Specs in this directory run against a running StatBus and sign in as an e2e admin.

Once per slot, create the account and keep its password outside the repository:

```bash
pw=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)'#A1'
printf '%s' "$pw" > tmp/e2e-admin.pw && chmod 600 tmp/e2e-admin.pw
echo "SELECT email FROM public.user_create(p_display_name => 'E2E Admin', p_email => 'e2e.admin@statbus.org', p_statbus_role => 'admin_user'::statbus_role, p_password => '$pw');" | ./sb psql
```

Run from `app/`:

```bash
eval "$(fnm env)" && cd app && fnm use
pnpm run test:e2e                                  # local development slot
E2E_BASE_URL=https://test.statbus.org:3031 E2E_PASSWORD_FILE=... pnpm run test:e2e
```

`E2E_EMAIL` (default `e2e.admin@statbus.org`) and `E2E_PASSWORD_FILE` (default `../tmp/e2e-admin.pw`)
pick the account. Specs assert on `data-*` attributes and on rows read back through `/rest`, and
delete what they create.

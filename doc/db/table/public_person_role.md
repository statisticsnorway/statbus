```sql
                                                            Table "public.person_role"
   Column   |           Type           | Collation | Nullable |           Default            | Storage  | Compression | Stats target | Description 
------------+--------------------------+-----------+----------+------------------------------+----------+-------------+--------------+-------------
 id         | integer                  |           | not null | generated always as identity | plain    |             |              | 
 code       | text                     |           | not null |                              | extended |             |              | 
 name       | text                     |           | not null |                              | extended |             |              | 
 enabled    | boolean                  |           | not null |                              | plain    |             |              | 
 custom     | boolean                  |           | not null |                              | plain    |             |              | 
 created_at | timestamp with time zone |           | not null | statement_timestamp()        | plain    |             |              | 
 updated_at | timestamp with time zone |           | not null | statement_timestamp()        | plain    |             |              | 
Indexes:
    "person_role_pkey" PRIMARY KEY, btree (id)
    "ix_person_role_enabled" btree (enabled)
    "ix_person_role_enabled_code" UNIQUE, btree (enabled, code)
    "person_role_code_key" UNIQUE CONSTRAINT, btree (code)
    "person_role_name_key" UNIQUE CONSTRAINT, btree (name)
Referenced by:
    TABLE "person_for_unit" CONSTRAINT "person_for_unit_person_role_id_fkey" FOREIGN KEY (person_role_id) REFERENCES person_role(id)
Policies:
    POLICY "person_role_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "person_role_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "person_role_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "person_role_id_not_null" NOT NULL "id"
    "person_role_code_not_null" NOT NULL "code"
    "person_role_name_not_null" NOT NULL "name"
    "person_role_enabled_not_null" NOT NULL "enabled"
    "person_role_custom_not_null" NOT NULL "custom"
    "person_role_created_at_not_null" NOT NULL "created_at"
    "person_role_updated_at_not_null" NOT NULL "updated_at"
Triggers:
    shipped_row_guard BEFORE INSERT OR DELETE OR UPDATE ON person_role FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard()
    trigger_prevent_person_role_id_update BEFORE UPDATE OF id ON person_role FOR EACH ROW EXECUTE FUNCTION admin.prevent_id_update()
Access method: heap

```

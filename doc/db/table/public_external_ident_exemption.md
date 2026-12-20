```sql
                                                                                       Table "public.external_ident_exemption"
     Column      |           Type           | Collation | Nullable |           Default            | Storage  | Compression | Stats target |                               Description                                
-----------------+--------------------------+-----------+----------+------------------------------+----------+-------------+--------------+--------------------------------------------------------------------------
 id              | integer                  |           | not null | generated always as identity | plain    |             |              | 
 type_id         | integer                  |           | not null |                              | plain    |             |              | 
 ident           | text                     |           | not null |                              | extended |             |              | 
 reason          | text                     |           | not null |                              | extended |             |              | Why the value is accepted, e.g. 'present before the rule of 2026-12-02'.
 edit_by_user_id | integer                  |           | not null | auth.uid()                   | plain    |             |              | Who recorded the exemption.
 edit_at         | timestamp with time zone |           | not null | statement_timestamp()        | plain    |             |              | When the exemption was recorded.
Indexes:
    "external_ident_exemption_pkey" PRIMARY KEY, btree (id)
    "external_ident_exemption_type_ident_key" UNIQUE CONSTRAINT, btree (type_id, ident)
    "ix_external_ident_exemption_edit_by_user_id" btree (edit_by_user_id)
Foreign-key constraints:
    "external_ident_exemption_edit_by_user_id_fkey" FOREIGN KEY (edit_by_user_id) REFERENCES auth."user"(id) ON DELETE RESTRICT
    "external_ident_exemption_type_id_fkey" FOREIGN KEY (type_id) REFERENCES external_ident_type(id) ON DELETE CASCADE
Policies:
    POLICY "external_ident_exemption_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "external_ident_exemption_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "external_ident_exemption_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "external_ident_exemption_id_not_null" NOT NULL "id"
    "external_ident_exemption_type_id_not_null" NOT NULL "type_id"
    "external_ident_exemption_ident_not_null" NOT NULL "ident"
    "external_ident_exemption_reason_not_null" NOT NULL "reason"
    "external_ident_exemption_edit_by_user_id_not_null" NOT NULL "edit_by_user_id"
    "external_ident_exemption_edit_at_not_null" NOT NULL "edit_at"
Triggers:
    external_ident_exemption_add_guard BEFORE INSERT ON external_ident_exemption FOR EACH ROW EXECUTE FUNCTION admin.external_ident_exemption_add_guard()
    external_ident_exemption_remove_guard BEFORE DELETE ON external_ident_exemption FOR EACH ROW EXECUTE FUNCTION admin.external_ident_exemption_remove_guard()
Access method: heap

```

**Comment:** A stored identifier value that may keep failing its type's rule (external_ident_type.value_expression), e.g. a 5-digit number issued before 9 digits were required. Keyed by type and value rather than by the external_ident row, because an import replaces rows: the same value imported again stays accepted. Recorded by public.external_ident_type_rule_apply; emptied with the units by public.reset.

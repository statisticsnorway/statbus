```sql
                                   Table "public.legal_form_used_row"
 Column |  Type   | Collation | Nullable | Default | Storage | Compression | Stats target | Description 
--------+---------+-----------+----------+---------+---------+-------------+--------------+-------------
 id     | integer |           | not null |         | plain   |             |              | 
Indexes:
    "legal_form_used_row_pkey" PRIMARY KEY, btree (id)
Policies:
    POLICY "legal_form_used_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "legal_form_used_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "legal_form_used_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "legal_form_used_row_id_not_null" NOT NULL "id"
Access method: heap

```

**Comment:** The legal_form rows statistical units use (with their ancestors where the list is a tree), as of the worker's last derive (legal_form_used_derive from legal_form_used_def). Names and codes live in public.legal_form; public.legal_form_used reads them from there.

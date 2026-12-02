```sql
                                  Table "public.data_source_used_row"
 Column |  Type   | Collation | Nullable | Default | Storage | Compression | Stats target | Description 
--------+---------+-----------+----------+---------+---------+-------------+--------------+-------------
 id     | integer |           | not null |         | plain   |             |              | 
Indexes:
    "data_source_used_row_pkey" PRIMARY KEY, btree (id)
Policies:
    POLICY "data_source_used_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "data_source_used_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "data_source_used_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "data_source_used_row_id_not_null" NOT NULL "id"
Access method: heap

```

**Comment:** The data_source rows statistical units use (with their ancestors where the list is a tree), as of the worker's last derive (data_source_used_derive from data_source_used_def). Names and codes live in public.data_source; public.data_source_used reads them from there.

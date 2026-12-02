```sql
                                     Table "public.sector_used_row"
 Column |  Type   | Collation | Nullable | Default | Storage | Compression | Stats target | Description 
--------+---------+-----------+----------+---------+---------+-------------+--------------+-------------
 id     | integer |           | not null |         | plain   |             |              | 
Indexes:
    "sector_used_row_pkey" PRIMARY KEY, btree (id)
Policies:
    POLICY "sector_used_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "sector_used_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "sector_used_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "sector_used_row_id_not_null" NOT NULL "id"
Access method: heap

```

**Comment:** The sector rows statistical units use (with their ancestors where the list is a tree), as of the worker's last derive (sector_used_derive from sector_used_def). Names and codes live in public.sector; public.sector_used reads them from there.

```sql
                                    Table "public.country_used_row"
 Column |  Type   | Collation | Nullable | Default | Storage | Compression | Stats target | Description 
--------+---------+-----------+----------+---------+---------+-------------+--------------+-------------
 id     | integer |           | not null |         | plain   |             |              | 
Indexes:
    "country_used_row_pkey" PRIMARY KEY, btree (id)
Policies:
    POLICY "country_used_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "country_used_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "country_used_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "country_used_row_id_not_null" NOT NULL "id"
Access method: heap

```

**Comment:** The country rows statistical units use (with their ancestors where the list is a tree), as of the worker's last derive (country_used_derive from country_used_def). Names and codes live in public.country; public.country_used reads them from there.

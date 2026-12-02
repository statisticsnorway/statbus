```sql
                               Table "public.activity_category_used_row"
 Column |  Type   | Collation | Nullable | Default | Storage | Compression | Stats target | Description 
--------+---------+-----------+----------+---------+---------+-------------+--------------+-------------
 id     | integer |           | not null |         | plain   |             |              | 
Indexes:
    "activity_category_used_row_pkey" PRIMARY KEY, btree (id)
Policies:
    POLICY "activity_category_used_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "activity_category_used_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "activity_category_used_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "activity_category_used_row_id_not_null" NOT NULL "id"
Access method: heap

```

**Comment:** The activity_category rows statistical units use (with their ancestors where the list is a tree), as of the worker's last derive (activity_category_used_derive from activity_category_used_def). Names and codes live in public.activity_category; public.activity_category_used reads them from there.

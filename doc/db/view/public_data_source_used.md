```sql
                       View "public.data_source_used"
 Column |  Type   | Collation | Nullable | Default | Storage  | Description 
--------+---------+-----------+----------+---------+----------+-------------
 id     | integer |           |          |         | plain    | 
 code   | text    |           |          |         | extended | 
 name   | text    |           |          |         | extended | 
View definition:
 SELECT s.id,
    s.code,
    s.name
   FROM data_source s
     JOIN data_source_used_row u ON u.id = s.id
  WHERE s.enabled
  ORDER BY s.code;
Options: security_invoker=on

```

**Comment:** The data_source rows units use, with their current names and codes from public.data_source: what the search filter lists. Which rows are used is public.data_source_used_row.

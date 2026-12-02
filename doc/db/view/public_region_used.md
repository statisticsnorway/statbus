```sql
                              View "public.region_used"
 Column |       Type        | Collation | Nullable | Default | Storage  | Description 
--------+-------------------+-----------+----------+---------+----------+-------------
 id     | integer           |           |          |         | plain    | 
 path   | ltree             |           |          |         | extended | 
 level  | integer           |           |          |         | plain    | 
 label  | character varying |           |          |         | extended | 
 code   | character varying |           |          |         | extended | 
 name   | text              |           |          |         | extended | 
View definition:
 SELECT r.id,
    r.path,
    r.level,
    r.label,
    r.code,
    r.name
   FROM region r
     JOIN region_used_row u ON u.id = r.id
  ORDER BY (nlevel(r.path)), r.path;
Options: security_invoker=on

```

**Comment:** The region rows units use, with their current names and codes from public.region: what the search filter lists. Which rows are used is public.region_used_row.

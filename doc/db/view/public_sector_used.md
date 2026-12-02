```sql
                              View "public.sector_used"
 Column |       Type        | Collation | Nullable | Default | Storage  | Description 
--------+-------------------+-----------+----------+---------+----------+-------------
 id     | integer           |           |          |         | plain    | 
 path   | ltree             |           |          |         | extended | 
 label  | character varying |           |          |         | extended | 
 code   | character varying |           |          |         | extended | 
 name   | text              |           |          |         | extended | 
View definition:
 SELECT s.id,
    s.path,
    s.label,
    s.code,
    s.name
   FROM sector s
     JOIN sector_used_row u ON u.id = s.id
  WHERE s.enabled
  ORDER BY s.path;
Options: security_invoker=on

```

**Comment:** The sector rows units use, with their current names and codes from public.sector: what the search filter lists. Which rows are used is public.sector_used_row.

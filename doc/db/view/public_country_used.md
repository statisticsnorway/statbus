```sql
                         View "public.country_used"
 Column |  Type   | Collation | Nullable | Default | Storage  | Description 
--------+---------+-----------+----------+---------+----------+-------------
 id     | integer |           |          |         | plain    | 
 iso_2  | text    |           |          |         | extended | 
 name   | text    |           |          |         | extended | 
View definition:
 SELECT c.id,
    c.iso_2,
    c.name
   FROM country c
     JOIN country_used_row u ON u.id = c.id
  WHERE c.enabled
  ORDER BY c.id;
Options: security_invoker=on

```

**Comment:** The country rows units use, with their current names and codes from public.country: what the search filter lists. Which rows are used is public.country_used_row.

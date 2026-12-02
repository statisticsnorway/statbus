```sql
                       View "public.legal_form_used"
 Column |  Type   | Collation | Nullable | Default | Storage  | Description 
--------+---------+-----------+----------+---------+----------+-------------
 id     | integer |           |          |         | plain    | 
 code   | text    |           |          |         | extended | 
 name   | text    |           |          |         | extended | 
View definition:
 SELECT lf.id,
    lf.code,
    lf.name
   FROM legal_form lf
     JOIN legal_form_used_row u ON u.id = lf.id
  WHERE lf.enabled
  ORDER BY lf.id;
Options: security_invoker=on

```

**Comment:** The legal_form rows units use, with their current names and codes from public.legal_form: what the search filter lists. Which rows are used is public.legal_form_used_row.

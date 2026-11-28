# 3y64xw: how the installer asks the country (sketch for check 1)

Today (standalone/private): two questions, name then code. A code that is not a country only gets a warning.

```
  Which country does this installation serve? Its name is shown in the web interface, for example Norway.
  Suggested from the domain no.statbus.org; press Enter to accept it.
  Country name [Norway]:
  The country's code: two or three lowercase letters, used in container names and the subdomain, for example no for Norway.
  Suggested from Norway; press Enter to accept it.
  Country code [no]:
```

All three options below make it **one question**. The name comes from StatBus's country table. A code not in the table is refused, so there's no warning to press past. Development still accepts an invented code (e.g. `local`).

## A. Type the code, the installer names the country

```
  Which country does this installation serve? Type its two-letter code.
  Suggested from the domain no.statbus.org; press Enter to accept it.
  Country code [no]: ug
  ug is Uganda. Press Enter to confirm, or type another code [ug]:
```
A wrong code:
```
  Country code [no]: uk
  uk is not a country code StatBus knows. Did you mean gb (United Kingdom)? Type the code, or ? for the list.
```

## B. A numbered list, no typing of codes

```
  Which country does this installation serve?
    1 af Afghanistan   2 al Albania   3 dz Algeria ... (249 countries, paged)
  Number, or press Enter for no Norway (from the domain no.statbus.org) [no]:
```
It's long. A filter would be needed in practice ("type part of the name").

## C. Type the code, or the name, or Enter on an empty answer for the list

```
  Which country does this installation serve? Type its code or name, ? for the list.
  Suggested from the domain no.statbus.org; press Enter to accept it.
  Country [no Norway]: uga
  uga is Uganda (ug). Press Enter to confirm [ug]:
  Country [no Norway]: ?
    ug Uganda   ua Ukraine   ae United Arab Emirates ... (matches page by page; type letters to narrow)
```

**Recommendation: C.** It accepts what people know: the code (`ug`), the three-letter code (`uga`) or the name (`Uganda`). It always plays the answer back as code plus name before going on, and `?` covers anyone who knows neither. The code it stores is always the table's two-letter code, which then becomes DEPLOYMENT_SLOT_CODE and preselects the country in Getting started (check 3).

Unattended installs (answers file or environment): the same rule refuses a code that's not in the table, naming the nearest match, instead of today's note.

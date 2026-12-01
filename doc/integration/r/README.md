# R Integration with StatBus REST API

This guide shows you how to integrate with the StatBus REST API using R.

## Prerequisites

- R 4.0 or higher (download from [r-project.org](https://www.r-project.org/))
- Bash shell (available on Linux, macOS, WSL2, or Git for Windows)
- StatBus API credentials

## Quick Start

1. **Run the setup script:**
   ```bash
   ./setup.sh
   ```
   
   This will:
   - Check if R is installed
   - Create a `.env` file template
   - Prompt you to edit the `.env` file with your credentials
   - Install required R packages (httr2, ggplot2, dotenv)
   - Test the API connection

2. **Edit the `.env` file:**
   
   Open `.env` in a text editor and replace the placeholder values:
   ```bash
   API_URL=https://your-statbus-url
   API_KEY=your-api-key-here
   ```

3. **Run the example:**
   ```bash
   Rscript example.r
   ```
   
   Or open `example.r` in RStudio and run it interactively.

## What the Example Does

The `example.r` script:
- Loads configuration from the `.env` file using the `dotenv` package
- Connects to the StatBus REST API
- Fetches statistical history data (establishment counts by year)
- Creates a bar chart visualization showing the trend over time
- Displays the chart (saves to `establishments_by_year.png` in non-interactive mode)

## Manual Setup

If you prefer to set up manually in R:

```r
# Install packages (one-time setup)
install.packages("httr2")
install.packages("ggplot2")
install.packages("dotenv")
```

## Required Packages

- **httr2**: Modern HTTP client for API calls
- **ggplot2**: Data visualization (part of tidyverse)
- **dotenv**: Load environment variables from .env file

## API Usage Example

Here's a simple example of calling the StatBus API:

```r
library(httr2)
library(dotenv)

# Load environment variables
load_dot_env()

api_url <- Sys.getenv("API_URL")
api_key <- Sys.getenv("API_KEY")

# Make API request
url <- paste0(api_url, "/rest/statistical_history")
response <- request(url) |>
  req_url_query(
    select = "year,countable_count",
    unit_type = "eq.establishment",
    resolution = "eq.year"
  ) |>
  req_headers(Authorization = paste("Bearer", api_key)) |>
  req_perform()

# Parse response
data <- resp_body_json(response)
```

## Windows Quick Start

No setup script needed — just install the packages and run:

1. **Install R** from [r-project.org](https://www.r-project.org/) (4.0+), or use the R bundled with [RStudio](https://posit.co/download/rstudio-desktop/)

2. **Install packages** (from PowerShell):
   ```powershell
   Rscript -e "install.packages(c('ggplot2','httr2','dotenv'), repos='https://cloud.r-project.org')"
   ```

   If `Rscript` is not on your PATH (common when R is installed via RStudio), use the full path:
   ```powershell
   & "C:\Program Files\R\R-4.5.2\bin\Rscript.exe" -e "install.packages(c('ggplot2','httr2','dotenv'), repos='https://cloud.r-project.org')"
   ```

3. **Create a `.env` file** in the same directory:
   ```
   API_URL=https://your-statbus-url
   API_KEY=your-api-key-here
   ```

4. **Run the example:**
   ```powershell
   Rscript example.r
   ```

   Or with full path:
   ```powershell
   & "C:\Program Files\R\R-4.5.2\bin\Rscript.exe" example.r
   ```

   The chart will be saved to `establishments_by_year.png`.

> **Tip:** To add R to your PATH permanently so you can just type `Rscript`, run in PowerShell:
> ```powershell
> [Environment]::SetEnvironmentVariable("Path", "$([Environment]::GetEnvironmentVariable('Path', 'User'));C:\Program Files\R\R-4.5.2\bin", "User")
> ```
> Then restart your terminal.

## Writing a CSV for import

StatBus imports CSV files in UTF-8 and reads every value as text. A file written from R imports as
meant when R reads and writes it in UTF-8, keeps identifiers as text, and quotes every value.

```r
units <- read.csv("source.csv", fileEncoding = "UTF-8",
                  colClasses = "character", na.strings = "")
units[is.na(units)] <- ""
write.csv(units, "for_statbus.csv", row.names = FALSE,
          fileEncoding = "UTF-8")
```

The same with readr, which reads and writes UTF-8 by default:

```r
library(readr)
units <- read_csv("source.csv", col_types = cols(.default = col_character()))
units[is.na(units)] <- ""
write_csv(units, "for_statbus.csv", quote = "all")
```

Both write the same file, on Windows and elsewhere:

```
"tax_ident","name","physical_address_part1","employees","ice_ident"
"0012345","Café du Nord","Rue N° 5, Fès","12",""
"9000000000","Øst Handel","Storgata 1","","000980710904006"
```

Why each part matters:

- **UTF-8 on both read and write.** R before 4.2 on Windows runs in Latin-1. A UTF-8 file read
  there without `fileEncoding = "UTF-8"` gives each accented letter as two characters, so
  `nchar("Café du Nord")` is 13 and `toupper()` gives `CAFé`. Anything that works on characters,
  such as shuffling letters to make test data, splits them, and writing the result as UTF-8
  stores `Café` as `CafÃ©` and `N°` as `NÂ°`. StatBus refuses such a file at upload, naming the
  line. State the encoding on both read and write, or set it once (below).
- **Identifiers as text** (`colClasses = "character"`). Read as numbers, `0012345` becomes `12345`
  and `9000000000` becomes `9e+09`, so two units can end up with the same identifier. Never call
  `as.numeric()` on an identifier.
- **Empty for missing.** `write.csv` writes a missing value as `NA`. StatBus reads `NA` as empty
  too, but `""` says it plainly.
- **Every value quoted.** A quoted value keeps its leading zeros and its commas in any program that
  opens the file. StatBus reads quoted and unquoted headers and values alike.
- **Do not re-save the file in Excel.** Excel opens `000980710904006` as the number
  `9.80711E+11`, dropping its leading zeros, and saves it that way. If Excel is needed, import
  with *Data > From Text/CSV*, file origin *65001: Unicode (UTF-8)*, set the identifier columns to
  *Text*, and save as *CSV UTF-8*.

### Make UTF-8 the default once, on Windows

R 4.2 and later on Windows 10 (1903) or 11 run in UTF-8 already; check with
`l10n_info()$"UTF-8"`, which prints `TRUE`. On an older R, add this line to the file `.Rprofile`
in your home folder (in R, `path.expand("~")` shows where), and R reads and writes files in UTF-8
by default:

```r
options(encoding = "UTF-8")
```

In RStudio, also set *Tools > Global Options > Code > Saving > Default text encoding* to UTF-8.

## Using with RStudio

1. Open RStudio
2. Set working directory to this folder: `Session > Set Working Directory > Choose Directory`
3. Open `example.r`
4. Make sure `.env` is configured with your credentials
5. Run the script line by line or all at once

## Troubleshooting

### Package Not Found
If you get an error about missing packages, install them manually:
```r
install.packages(c("httr2", "ggplot2", "dotenv"))
```

### Error: 'load_dot_env' not found
Make sure the `dotenv` package is installed:
```r
install.packages("dotenv")
```

### API Connection Error
- Verify your `.env` file has the correct URL and API key
- Check that your API key is still valid
- Ensure you have network access to the StatBus instance
- Try running the test in `setup.sh` again

### R Not Found
Install R from [r-project.org](https://www.r-project.org/) or [RStudio](https://posit.co/download/rstudio-desktop/)

### Chart Doesn't Display
If running non-interactively (with `Rscript`), the chart is saved to `establishments_by_year.png` in the current directory. Open this file to view the chart.

In RStudio, charts should display in the Plots pane.

## Next Steps

- Explore other API endpoints in your StatBus instance at `/rest/`
- Modify `example.r` to fetch different data sets
- Create custom analyses and visualizations based on your needs
- Use RStudio for interactive data exploration

library(httr)
library(rvest)
library(dplyr)
library(tidyr)
library(stringr)
library(purrr)

# 1. Fetch the 2025 Form 10-K from SEC EDGAR with a compliant User-Agent
url_10k <- "https://www.sec.gov/Archives/edgar/data/923796/000119312526071747/geo-20251231.htm"

res <- GET(
  url_10k,
  user_agent(
    "AcademicResearch/1.0 on behalf of Carwil Bjork-James (c.bjork-james@vanderbilt.edu)"
  ),
  add_headers(`Accept-Encoding` = "gzip, deflate")
)
stop_for_status(res)

doc <- read_html(content(res, as = "text", encoding = "UTF-8"))

all_tables <- html_elements(doc, "table")

# 2. Match all Item 1 facility tables
is_facility_table <- map_lgl(all_tables, function(tbl) {
  txt <- html_text2(tbl)
  str_detect(txt, "Facility Name") &&
    str_detect(txt, "Primary\\s*Customer") &&
    str_detect(txt, "Security\\s*Level|Managed")
})

fac_tables <- all_tables[is_facility_table]
message("Matched ", length(fac_tables), " facility table(s).")

# 3. Extract non-empty cells per row (immune to colspan spacer shifts)
parse_geo_table <- function(tbl_node) {
  rows <- html_elements(tbl_node, "tr")

  map_dfr(rows, function(tr) {
    cells <- html_elements(tr, "th, td")
    vals <- html_text2(cells) |>
      str_replace_all("[\r\n\t\u00a0]+", " ") |>
      str_squish()

    vals <- vals[vals != ""]
    n <- length(vals)
    if (n == 0) {
      return(NULL)
    }

    # Case A: Single-cell section banner (e.g. "Secure Services — Western Region:")
    if (n == 1) {
      return(tibble(
        raw_section_header = vals[1],
        facility_raw = NA_character_,
        capacity_raw = NA_character_,
        primary_customer = NA_character_,
        facility_type = NA_character_,
        security_level = NA_character_,
        contract_start = NA_character_,
        base_period = NA_character_,
        renewal_options = NA_character_,
        tenure = NA_character_
      ))
    }

    # Case B: Idle facility row (Name, Capacity, "Idle", [Tenure])
    if (
      n %in% c(3, 4) && str_detect(vals[3], regex("^Idle$", ignore_case = TRUE))
    ) {
      return(tibble(
        raw_section_header = NA_character_,
        facility_raw = vals[1],
        capacity_raw = vals[2],
        primary_customer = "Idle",
        facility_type = "Idle",
        security_level = NA_character_,
        contract_start = NA_character_,
        base_period = NA_character_,
        renewal_options = NA_character_,
        tenure = if (n == 4) vals[4] else NA_character_
      ))
    }

    # Case C: Standard 9-column facility row (or 8-column if tenure is blank)
    length(vals) <- 9
    tibble(
      raw_section_header = NA_character_,
      facility_raw = vals[1],
      capacity_raw = vals[2],
      primary_customer = vals[3],
      facility_type = vals[4],
      security_level = vals[5],
      contract_start = vals[6],
      base_period = vals[7],
      renewal_options = vals[8],
      tenure = vals[9]
    )
  })
}

# 4. Build raw tibble
geo_facilities_raw <- map_dfr(fac_tables, parse_geo_table, .id = "table_id")

# 5. Clean step-by-step (no fragile multi-block pipes)
geo_step1 <- fill(geo_facilities_raw, raw_section_header, .direction = "down")

geo_step2 <- filter(
  geo_step1,
  !is.na(facility_raw),
  !str_detect(
    facility_raw,
    regex("^Facility Name|^Total|^Subtotal", ignore_case = TRUE)
  )
)

geo_facilities <- mutate(
  geo_step2,
  segment = case_when(
    str_detect(
      raw_section_header,
      regex("Reentry", ignore_case = TRUE)
    ) ~ "Reentry Services",
    str_detect(
      raw_section_header,
      regex("International|Australia|South Africa", ignore_case = TRUE)
    ) ~ "International Services",
    TRUE ~ "U.S. Secure Services"
  ),
  region = case_when(
    str_detect(
      raw_section_header,
      regex("Eastern|Central|Western", ignore_case = TRUE)
    ) ~ str_remove(raw_section_header, ":$"),
    segment == "International Services" &
      str_detect(facility_raw, "Australia") ~ "Australia",
    segment == "International Services" &
      str_detect(facility_raw, "South Africa") ~ "South Africa",
    TRUE ~ NA_character_
  ),
  footnotes = str_extract(facility_raw, "\\([0-9,\\s]+\\)$") |>
    str_remove_all("[\\(\\)]"),
  facility_clean = str_remove(facility_raw, "\\s*\\([0-9,\\s]+\\)$") |>
    str_squish(),
  country = case_when(
    str_detect(facility_clean, "Australia$") ~ "Australia",
    str_detect(facility_clean, "South Africa$") ~ "South Africa",
    TRUE ~ "United States"
  ),
  capacity = readr::parse_number(capacity_raw)
)

# 6. Inspect result
print(nrow(geo_facilities))
print(head(geo_facilities), width = Inf)

# 5. Quick verification summary by country, segment, and facility type
summary_breakdown <- geo_facilities |>
  group_by(country, segment, facility_type) |>
  summarise(
    n_facilities = n(),
    total_beds = sum(capacity, na.rm = TRUE),
    .groups = "drop"
  )

print(summary_breakdown, n = 50)

# 7. Flag ICE-customer facilities
# primary_customer spellings containing ICE: "ICE", "ICE - IGA", "ICE-IGA",
# "ICE / USMS", "USMS / ICE". facility_type alone does NOT identify ICE use
# (e.g. Federal Detention also covers USMS-only rows).
geo_facilities <- geo_facilities |>
  mutate(is_ice = str_detect(primary_customer, "ICE"))

stopifnot(sum(geo_facilities$is_ice) == 22)

# 8. Save outputs
saveRDS(geo_facilities, here::here("data", "geo_facilities_10k_2025.rds"))
readr::write_csv(geo_facilities, here::here("data", "geo_facilities_10k_2025.csv"))

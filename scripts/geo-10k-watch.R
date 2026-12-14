#!/usr/bin/env Rscript
# geo-10k-watch.R — daily check for a new GEO Group 10-K on SEC EDGAR.
# Installed via the Feb 15 reminder (scripts/geo-10k-watch-start.ics).
# Compares the most recent 10-K accession number on EDGAR against a state
# file; on a new filing, logs it, downloads the primary document to
# data/geo/, updates the state file, and sends a macOS notification.
# Safe to run repeatedly — it no-ops when nothing has changed.

ua <- "AcademicResearch/1.0 on behalf of Carwil Bjork-James (c.bjork-james@vanderbilt.edu)"
cik <- "0000923796" # The GEO Group, Inc.

setwd("/Users/bjorkjcr/Dropbox/R/ice-detention")
dir.create("data/geo", showWarnings = FALSE)
state_file <- "data/geo/watch-state.tsv" # one line: accession<TAB>filingDate
log_file <- "data/geo/watch.log"
log <- function(...) cat(format(Sys.time()), ..., "\n", file = log_file, append = TRUE)

# cron starts in $HOME, where .Rprofile does not load renv — activate explicitly
if (file.exists("renv/activate.R")) source("renv/activate.R")

# Known latest filing at install time: FY2025 10-K, filed 2026-02-25
if (!file.exists(state_file)) {
  writeLines("0001193125-26-071747\t2026-02-25", state_file)
}

fail <- function(e) {
  log("ERROR", conditionMessage(e))
  quit(save = "no", status = 1)
}
tmp <- tempfile(fileext = ".json")
tryCatch(
  download.file(
    sprintf("https://data.sec.gov/submissions/CIK%s.json", cik), tmp,
    headers = c("User-Agent" = ua), mode = "wb", quiet = TRUE
  ),
  error = fail
)

rec <- jsonlite::fromJSON(tmp, simplifyVector = TRUE)$filings$recent
i <- which(rec$form == "10-K")[1] # filings are reverse-chronological
accession <- rec$accessionNumber[i]
filing_date <- rec$filingDate[i]
document <- rec$primaryDocument[i]

known_acc <- strsplit(readLines(state_file)[1], "\t", fixed = TRUE)[[1]][1]
if (identical(accession, known_acc)) {
  quit(save = "no", status = 0) # nothing new
}

log("NEW", accession, filing_date)
acc_nodash <- gsub("-", "", accession, fixed = TRUE)
dest <- file.path("data/geo", paste0("geo-10k-", filing_date, ".htm"))
tryCatch(
  download.file(
    sprintf(
      "https://www.sec.gov/Archives/edgar/data/%s/%s/%s", cik, acc_nodash, document
    ),
    dest, headers = c("User-Agent" = ua), mode = "wb", quiet = TRUE
  ),
  error = fail
)
writeLines(paste(accession, filing_date, sep = "\t"), state_file)
system(sprintf(
  "osascript -e 'display notification \"GEO Group 10-K filed %s (%s), saved to data/geo/\" with title \"New GEO 10-K\"'",
  filing_date, accession
))

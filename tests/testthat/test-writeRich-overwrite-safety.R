# writeRich(overwrite = TRUE) must not cost the user the result already on disk.
# Fixtures come from helper-tested.R; every folder is written under tempdir().

# A folder holding the reference result (result, tested, detail and manifest)
# and a file writeRich() did not write.
old_result_folder <- function() {
  d <- tempfile("rich-io-safety-")
  writeRich(.fora_reference(), d)
  writeLines("user notes", file.path(d, "keep.txt"))
  d
}

# Name and content of every file, so a changed, missing or leftover file shows.
folder_state <- function(d) {
  files <- sort(list.files(d, all.files = TRUE, no.. = TRUE))
  stats::setNames(unname(tools::md5sum(file.path(d, files))), files)
}

# Overwrite `d` with `new` while the `nth` file write is replaced by `broken`.
overwrite_with_broken_write <- function(new, d, nth, broken) {
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  testthat::with_mocked_bindings(
    writeRich(new, d, overwrite = TRUE),
    .rich_io_write_lines = function(lines, file) {
      count <<- count + 1L
      if (count == nth) broken(write_lines, lines, file) else write_lines(lines, file)
    },
    .package = "richR"
  )
}

test_that("a write that fails part-way keeps the old result", {
  # Catches the old files being removed or overwritten before every new file
  # is on disk.
  new <- .fora_reference(pvalue = 1)
  error_midway <- function(write_lines, lines, file) {
    write_lines(lines[1L], file)
    stop("simulated write failure")
  }
  # result.tsv, tested.tsv, detail.tsv, manifest.json
  for (nth in 1:4) {
    d <- old_result_folder()
    first <- readRich(d)
    before <- folder_state(d)
    expect_error(overwrite_with_broken_write(new, d, nth, error_midway),
                 "simulated write failure", info = paste("write", nth))
    expect_identical(folder_state(d), before, info = paste("write", nth))
    expect_identical(readRich(d), first, info = paste("write", nth))
  }
})

test_that("a short write that raises no error keeps the old result", {
  # Catches a full disk: base R reports it at most as a warning from close(),
  # so a truncated file must not be taken for a written one.
  new <- .fora_reference(pvalue = 1)
  short <- list(
    silent = function(write_lines, lines, file) {
      write_lines(utils::head(lines, 1L), file)
    },
    warning = function(write_lines, lines, file) {
      write_lines(lines, file)
      warning("Problem closing connection:  No space left on device")
    }
  )
  for (kind in names(short)) {
    d <- old_result_folder()
    first <- readRich(d)
    before <- folder_state(d)
    expect_error(overwrite_with_broken_write(new, d, 1L, short[[kind]]),
                 "writeRich.*previous result is unchanged", info = kind)
    expect_identical(folder_state(d), before, info = kind)
    expect_identical(readRich(d), first, info = kind)
  }
})

test_that("a successful overwrite leaves exactly the new result", {
  # Catches staged or moved-aside files left behind, a stale tested.tsv or
  # detail.tsv surviving, and a foreign file being swept up with them.
  d <- old_result_folder()
  bare <- methods::as(.fora_reference(pvalue = 1)@result, "richResult")
  expect_no_warning(writeRich(bare, d, overwrite = TRUE))
  expect_identical(sort(list.files(d, all.files = TRUE, no.. = TRUE)),
                   c("keep.txt", "manifest.json", "result.tsv"))
  expect_identical(readLines(file.path(d, "keep.txt")), "user notes")
  expect_identical(readRich(d), bare)
})

# Overwrite `d` with `new` while the renames picked by `fails` return FALSE.
overwrite_with_failing_rename <- function(new, d, fails) {
  rename <- richR:::.rich_io_rename
  count <- 0L
  testthat::with_mocked_bindings(
    writeRich(new, d, overwrite = TRUE),
    .rich_io_rename = function(from, to) {
      count <<- count + 1L
      if (fails(count)) FALSE else rename(from, to)
    },
    .package = "richR"
  )
}

test_that("a failed replacement step puts the old result back", {
  # Catches a half-swapped folder: some old files aside, some new ones in.
  new <- .fora_reference(pvalue = 1)
  # Four old files are moved aside (renames 1-4), four new ones in (5-8).
  for (nth in 1:8) {
    d <- old_result_folder()
    first <- readRich(d)
    before <- folder_state(d)
    expect_error(overwrite_with_failing_rename(new, d, function(n) n == nth),
                 "writeRich.*previous result is unchanged",
                 info = paste("rename", nth))
    expect_identical(folder_state(d), before, info = paste("rename", nth))
    expect_identical(readRich(d), first, info = paste("rename", nth))
  }
})

test_that("a replacement that cannot be undone is unreadable and loses nothing", {
  # Catches old and new tables accepted together by readRich(), and the only
  # copy of an old file being deleted with the temporary files.
  new <- .fora_reference(pvalue = 1)
  for (nth in c(2L, 6L, 8L)) {
    d <- old_result_folder()
    before <- folder_state(d)
    expect_error(overwrite_with_failing_rename(new, d, function(n) n >= nth),
                 "could not all be put back.*\\.writeRich-old-manifest\\.json",
                 info = paste("rename", nth))
    expect_error(readRich(d), "no manifest.json", info = paste("rename", nth))
    after <- folder_state(d)
    expect_true(all(before %in% after), info = paste("rename", nth))
    expect_false(any(grepl("^\\.writeRich-new-", names(after))),
                 info = paste("rename", nth))
  }
})

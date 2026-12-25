# richReport(overwrite = TRUE) must not cost the user the report already on
# disk. Fixtures come from helper-report.R and helper-write-failures.R; every
# folder is written under tempdir().

# Files richReport() did not write.
add_foreign <- function(d) {
  writeLines("user notes", file.path(d, "notes.txt"))
  dir.create(file.path(d, "extra"))
  writeLines("more notes", file.path(d, "extra", "x.txt"))
}

# The old report has two groups.
old_report_folder <- function() {
  d <- tempfile("report-safety-")
  richReport(.rp_fq(), d, figures = FALSE)
  add_foreign(d)
  d
}

# The new report has one group, so it lacks files the old one has.
write_new <- function(d, overwrite = TRUE) {
  richReport(.rp_fq()$q1, d, figures = FALSE, title = "new report",
             overwrite = overwrite)
}

# Name and content of every file and folder, hidden ones included, so a changed,
# missing or leftover entry shows. The generation time is blanked, so two writes
# of the same report compare equal.
report_state <- function(d) {
  entries <- sort(list.files(d, recursive = TRUE, all.files = TRUE,
                             include.dirs = TRUE, no.. = TRUE), method = "radix")
  content <- vapply(entries, function(f) {
    file <- file.path(d, f)
    if (dir.exists(file)) return("folder")
    if (!file.exists(file)) return(paste("broken link to", Sys.readlink(file)))
    text <- readChar(file, file.size(file), useBytes = TRUE)
    gsub("[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z", "<time>", text, useBytes = TRUE)
  }, character(1))
  stats::setNames(content, entries)
}

# The state without the temporary folders of an overwrite.
report_entries <- function(d) {
  state <- report_state(d)
  state[!startsWith(names(state), ".richReport-")]
}

new_report_state <- function() {
  d <- tempfile("report-safety-")
  write_new(d, overwrite = FALSE)
  add_foreign(d)
  report_state(d)
}

# Whether richReport() takes the folder for an intact report.
accepted <- function(d) {
  # A missing manifest.json also warns, from the reader.
  !inherits(suppressWarnings(try(richR:::.report_rerun_plan(d), silent = TRUE)),
            "try-error")
}

# Overwrite `d` while the `nth` file write is replaced by `broken`; returns the
# number of writes.
overwrite_with_broken_write <- function(d, nth, broken) {
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  testthat::with_mocked_bindings(
    write_new(d),
    .rich_io_write_lines = function(lines, file) {
      count <<- count + 1L
      if (count == nth) broken(write_lines, lines, file) else write_lines(lines, file)
    },
    .package = "richR"
  )
  count
}

# Overwrite `d`; `rename(n, from, to, real)` stands for the nth rename and
# `remove`, when given, for the deletes of the overwrite.
overwrite_with <- function(d, rename, remove = NULL) {
  real <- richR:::.rich_io_rename
  count <- 0L
  if (!is.null(remove)) {
    testthat::local_mocked_bindings(.report_remove = remove, .package = "richR")
  }
  testthat::with_mocked_bindings(
    write_new(d),
    .rich_io_rename = function(from, to) {
      count <<- count + 1L
      rename(count, from, to, real)
    },
    .package = "richR"
  )
}

# The five old entries are moved aside (renames 1-5: manifest.json, results,
# tables, report.html, rerun.R), then the five new ones in (6-10: results,
# tables, report.html, rerun.R, manifest.json).
failing <- function(which) {
  function(n, from, to, real) if (which(n)) FALSE else real(from, to)
}

write_count <- local({
  count <- NULL
  function() {
    if (is.null(count)) {
      d <- old_report_folder()  # built before the writer is mocked
      count <<- overwrite_with_broken_write(d, 0L, NULL)
    }
    count
  }
})

test_that("a write that fails part-way keeps the old report", {
  # Catches the old entries being removed or overwritten before every new file
  # is on disk.
  for (nth in seq_len(write_count())) {
    d <- old_report_folder()
    before <- report_state(d)
    expect_error(overwrite_with_broken_write(d, nth, broken_writes$error),
                 "simulated write failure", info = paste("write", nth))
    expect_identical(report_state(d), before, info = paste("write", nth))
    expect_true(accepted(d), info = paste("write", nth))
  }
})

test_that("a truncated file of the new report keeps the old report", {
  # Catches a short table, page or manifest being taken for a written one.
  for (kind in c("silent", "warning")) {
    for (nth in seq_len(write_count())) {
      info <- paste(kind, "write", nth)
      d <- old_report_folder()
      before <- report_state(d)
      expect_error(overwrite_with_broken_write(d, nth, broken_writes[[kind]]),
                   "richReport.*previous report is unchanged", info = info)
      expect_identical(report_state(d), before, info = info)
    }
  }
})

test_that("a successful overwrite leaves exactly the new report and the user's files", {
  # Catches old entries the new report lacks surviving, temporary folders left
  # behind, and a file richReport() did not write being swept up.
  d <- old_report_folder()
  expect_no_warning(write_new(d))
  expect_identical(report_state(d), new_report_state())
  expect_false(dir.exists(file.path(d, "results", "group_2")))
  expect_true(accepted(d))
})

test_that("a failed swap step puts the old report back", {
  # Catches a half-swapped folder, and a failed rename being ignored.
  for (nth in 1:10) {
    d <- old_report_folder()
    before <- report_state(d)
    expect_error(overwrite_with(d, failing(function(n) n == nth)),
                 "richReport.*previous report is unchanged",
                 info = paste("rename", nth))
    expect_identical(report_state(d), before, info = paste("rename", nth))
    expect_true(accepted(d), info = paste("rename", nth))
  }
})

test_that("a folder with a manifest is the old or the new report at every rename", {
  # Catches the manifest being placed before other entries, or left in place
  # while the old entries are moved aside: what a kill at that moment leaves.
  second <- new_report_state()
  # NA: every rename works; 8 and 10: a placement fails and is rolled back.
  for (fail in c(NA, 8L, 10L)) {
    d <- old_report_folder()
    first <- report_state(d)
    broken <- integer(0)
    tryCatch(
      overwrite_with(d, function(n, from, to, real) {
        done <- if (n %in% fail) FALSE else real(from, to)
        if (file.exists(file.path(d, "manifest.json"))) {
          seen <- report_entries(d)
          if (!identical(seen, first) && !identical(seen, second)) {
            broken <<- c(broken, n)
          }
        }
        done
      }),
      error = function(e) NULL
    )
    expect_identical(broken, integer(0), info = paste("failing", fail))
  }
})

test_that("a swap that cannot be undone is refused and can be recovered by hand", {
  # Catches old and new files accepted together, the only copy of an old entry
  # being deleted, and recovery steps that do not give the old report back.
  for (nth in c(3L, 7L, 10L)) {
    info <- paste("rename", nth)
    d <- old_report_folder()
    before <- report_state(d)
    expect_error(overwrite_with(d, failing(function(n) n >= nth)),
                 "could not all be put back.*\\.richReport-old-", info = info)
    expect_false(file.exists(file.path(d, "manifest.json")), info = info)
    expect_false(accepted(d), info = info)
    temporary <- list.files(d, "^\\.richReport-", all.files = TRUE)
    expect_identical(sub("-[^-]*$", "", temporary), ".richReport-old", info = info)
    # Move every entry back, replacing the one of the same name.
    aside <- file.path(d, temporary)
    for (entry in list.files(aside, all.files = TRUE, no.. = TRUE)) {
      unlink(file.path(d, entry), recursive = TRUE)
      file.rename(file.path(aside, entry), file.path(d, entry))
    }
    unlink(aside, recursive = TRUE)
    expect_identical(report_state(d), before, info = info)
  }
})

test_that("the old manifest stays back while an old entry is not restored", {
  # Catches a folder marked as a report again although its tables are still in
  # the temporary folder. Rename 7 places the new tables, rename 10 is the
  # rollback of the old ones.
  d <- old_report_folder()
  expect_error(overwrite_with(d, failing(function(n) n %in% c(7L, 10L))),
               "could not all be put back.*: manifest\\.json, tables\\.")
  expect_false(file.exists(file.path(d, "manifest.json")))
  expect_false(accepted(d))
})

test_that("old entries are not put back over new ones that cannot be deleted", {
  # Catches the old files being mixed into the new report: the last rename takes
  # effect but reports failure, and nothing can be deleted.
  second <- new_report_state()
  d <- old_report_folder()
  expect_error(
    suppressWarnings(overwrite_with(d, function(n, from, to, real) {
      done <- real(from, to)
      done && n != 10L
    }, remove = function(paths) 1L)),
    "could not all be put back.*\\.richReport-old-"
  )
  expect_identical(report_entries(d), second)
  expect_length(list.files(d, "^\\.richReport-old-", all.files = TRUE), 1L)
})

test_that("old entries that cannot be deleted are reported with the new report in place", {
  # Catches a failed delete of the old report going unnoticed, or turning a
  # finished overwrite into an error.
  second <- new_report_state()
  d <- old_report_folder()
  remove <- richR:::.report_remove
  expect_warning(
    overwrite_with(d, function(n, from, to, real) real(from, to),
                   remove = function(paths) {
                     if (any(grepl(".richReport-old-", paths, fixed = TRUE))) 1L
                     else remove(paths)
                   }),
    "\\.richReport-old-.*could not be removed"
  )
  expect_identical(report_entries(d), second)
  expect_true(accepted(d))
})

test_that("an interrupt during the swap waits until the swap is finished", {
  # Catches the renames being cut short, which leaves no report, and a temporary
  # folder left because its delete came after the interrupt was let through.
  skip_on_os("windows")  # pskill() cannot send an interrupt there
  # A busy wait: R acts on a pending interrupt here unless it is suspended.
  wait <- function() {
    start <- Sys.time()
    while (as.numeric(Sys.time() - start, units = "secs") < 0.1) NULL
  }
  wait()  # loads what it uses, so the probe cannot interrupt a lazy load
  skip_if_not(tryCatch({
    tools::pskill(Sys.getpid(), tools::SIGINT)
    wait()
    FALSE
  }, interrupt = function(e) TRUE), "SIGINT is ignored in this process")
  second <- new_report_state()
  d <- old_report_folder()
  remove <- richR:::.report_remove
  seen <- tryCatch(
    {
      overwrite_with(d, function(n, from, to, real) {
        if (n == 3L) {
          tools::pskill(Sys.getpid(), tools::SIGINT)
          wait()
        }
        real(from, to)
      }, remove = function(paths) {
        wait()  # a pending interrupt acts here, unless it is still suspended
        remove(paths)
      })
      wait()
      "no interrupt"
    },
    interrupt = function(e) "interrupted"
  )
  expect_identical(seen, "interrupted")
  expect_identical(report_state(d), second)
})

# The first write, into a new or empty folder.

# Write the two-group report into `d` while the `nth` file write is replaced by
# `broken`; returns the number of writes.
write_first_broken <- function(d, nth, broken, remove = richR:::.rich_io_remove) {
  x <- .rp_fq()
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  testthat::with_mocked_bindings(
    richReport(x, d, figures = FALSE),
    .rich_io_write_lines = function(lines, file) {
      count <<- count + 1L
      if (count == nth) broken(write_lines, lines, file) else write_lines(lines, file)
    },
    .rich_io_remove = remove,
    .package = "richR"
  )
  count
}

# Every file and folder under `d`, hidden ones included.
entries_in <- function(d) {
  sort(list.files(d, recursive = TRUE, all.files = TRUE, include.dirs = TRUE,
                  no.. = TRUE), method = "radix")
}

first_write_count <- local({
  count <- NULL
  function() {
    if (is.null(count)) {
      count <<- write_first_broken(tempfile("report-first-"), 0L, NULL)
    }
    count
  }
})

test_that("a first report that is not complete stops and leaves nothing", {
  # Catches a truncated table, page or manifest being accepted, with only a
  # warning or nothing, and files or subfolders of the call being left behind.
  for (kind in names(broken_writes)) {
    for (nth in seq_len(first_write_count())) {
      info <- paste(kind, "write", nth)
      d <- tempfile("report-first-")
      expect_error(write_first_broken(d, nth, broken_writes[[kind]]),
                   "richReport\\(\\): could not write.*no file of this call is left",
                   info = info)
      expect_identical(entries_in(d), character(0), info = info)
    }
  }
})

test_that("a failed first report removes only what it wrote", {
  # Catches the clean-up removing the folder the caller made, or a file that
  # appeared in it, or in one of its subfolders, while the report was written.
  d <- tempfile("report-first-")
  dir.create(d)
  expect_error(
    write_first_broken(d, first_write_count(), function(write_lines, lines, file) {
      writeLines("user notes", file.path(d, "notes.txt"))
      writeLines("more notes", file.path(d, "tables", "keep.txt"))
      # The only other file in its subfolder, and a hidden one.
      writeLines("hidden notes", file.path(d, "results", "group_1", ".notes"))
      broken_writes$silent(write_lines, lines, file)
    }),
    "richReport"
  )
  expect_identical(entries_in(d),
                   c("notes.txt", "results", "results/group_1",
                     "results/group_1/.notes", "tables", "tables/keep.txt"))
  expect_identical(readLines(file.path(d, "tables", "keep.txt")), "more notes")
})

test_that("an interrupted first report leaves nothing", {
  # Catches the clean-up running only for errors.
  d <- tempfile("report-first-")
  seen <- tryCatch(
    write_first_broken(d, 3L, function(write_lines, lines, file) {
      write_lines(lines[1L], file)
      signalCondition(structure(list(), class = c("interrupt", "condition")))
    }),
    interrupt = function(e) "interrupted"
  )
  expect_identical(seen, "interrupted")
  expect_identical(entries_in(d), character(0))
})

test_that("a first report that cannot be cleaned up names the files left", {
  # Catches the message claiming the folder is clean when it is not.
  d <- tempfile("report-first-")
  message <- tryCatch(
    write_first_broken(d, 2L, broken_writes$silent, remove = function(files) 1L),
    error = conditionMessage
  )
  expect_match(message, "could not be removed: rerun\\.R, results/group_1/")
  expect_false(grepl("no file of this call", message))
  expect_false(file.exists(file.path(d, "manifest.json")))
})

test_that("a first report with non-ASCII text succeeds quietly", {
  # Catches the written-completely check counting characters, not bytes, and a
  # finished report being cleaned away.
  d <- tempfile("report-first-")
  x <- .rp_fq()
  expect_no_condition(out <- withVisible(
    richReport(x, d, figures = FALSE, title = "caf\u00e9 \u65e5\u672c")))
  expect_identical(out, list(value = d, visible = FALSE))
  expect_true(accepted(d))
})

# The group folders inside a report are writeRich() folders of their own.

# A group without a tested table, whose cut-off result.tsv would still parse,
# and an ordinary group.
two_groups <- function() {
  q <- .rp_fq()
  list(bare = methods::as(q$q1@result, "richResult"), full = q$q2)
}

# R stops three bytes before the end of a file.
stop_short <- function(write_lines, lines, file) {
  write_lines(lines, file)
  bytes <- readBin(file, "raw", file.size(file))
  writeBin(utils::head(bytes, -3L), file)
  stop("simulated stop")
}

# Write a report while the `nth` write stops short and nothing is cleaned away,
# as when R is killed; returns the number of writes. An `nth` of 0 never stops.
stop_at <- function(d, x, nth, overwrite) {
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  try(suppressWarnings(testthat::with_mocked_bindings(
    richReport(x, d, figures = FALSE, overwrite = overwrite),
    .rich_io_write_lines = function(lines, file) {
      count <<- count + 1L
      if (count == nth) stop_short(write_lines, lines, file) else write_lines(lines, file)
    },
    .rich_io_remove = function(files) 1L,
    .report_remove = function(paths) 1L,
    .package = "richR"
  )), silent = TRUE)
  count
}

# Every group folder anywhere under `d`, temporary ones included, that reads as
# a result: "complete" when it is the result of that group, else "wrong".
group_folders <- function(d, x) {
  folders <- list.dirs(d)
  folders <- folders[grepl("^group_[0-9]+$", basename(folders))]
  found <- vapply(folders, function(folder) {
    read <- tryCatch(suppressWarnings(readRich(folder)), error = function(e) NULL)
    if (is.null(read)) return("refused")
    i <- as.integer(sub("group_", "", basename(folder)))
    if (identical(read, x[[i]])) "complete" else "wrong"
  }, character(1))
  found[found != "refused"]
}

test_that("a report that stops part-way never holds a cut-off group result", {
  # Catches a group's manifest.json being written before its tables, which makes
  # a half-written group folder read as a result.
  x <- two_groups()
  for (overwrite in c(FALSE, TRUE)) {
    folder <- function() if (overwrite) old_report_folder() else tempfile("report-groups-")
    whole <- folder()
    suppressWarnings(richReport(x, whole, figures = FALSE, overwrite = overwrite))
    expect_identical(unname(group_folders(whole, x)), c("complete", "complete"))
    writes <- stop_at(folder(), x, 0L, overwrite)
    complete <- 0L
    for (nth in seq_len(writes)) {
      d <- folder()
      stop_at(d, x, nth, overwrite)
      found <- group_folders(d, x)
      if (overwrite) {
        # The old report's own groups are untouched; look at the new files only.
        found <- found[grepl(".richReport-new-", names(found), fixed = TRUE)]
      }
      expect_false("wrong" %in% found, info = paste("overwrite", overwrite, "write", nth))
      # A first report is not one before all of it, the page included, is there.
      if (!overwrite) expect_false(accepted(d), info = paste("write", nth))
      complete <- complete + sum(found == "complete")
    }
    # Guards the test itself: the later stops do leave readable groups.
    expect_gt(complete, 0L)
  }
})

# Move `name` of folder `d` into a sibling folder and leave a relative link to
# it, which stops resolving once it is moved one level deeper.
link_out <- function(d, name) {
  store <- tempfile("report-store-", dirname(d))
  dir.create(store)
  file.rename(file.path(d, name), file.path(store, name))
  target <- file.path("..", basename(store), name)
  file.symlink(target, file.path(d, name))
  target
}

test_that("a relative link among the old entries is put back", {
  # Catches a link that dangles in the temporary folder being taken for gone:
  # never moved back, and left out of the error.
  skip_on_os("windows")
  d <- old_report_folder()
  target <- link_out(d, "results")
  before <- report_state(d)
  expect_error(overwrite_with(d, failing(function(n) n == 7L)),
               "the previous report is unchanged")
  expect_identical(Sys.readlink(file.path(d, "results")), target)
  expect_identical(report_state(d), before)
  expect_true(accepted(d))

  d <- old_report_folder()
  target <- link_out(d, "results")
  # Nothing can be moved back, so the link stays in the temporary folder.
  message <- tryCatch(overwrite_with(d, failing(function(n) n >= 7L)),
                      error = conditionMessage)
  expect_match(message, "could not all be put back")
  expect_match(message, "'\\.richReport-old-[^']*': manifest\\.json, results, ")
})

test_that("a failed first report keeps a file it could not open", {
  # Catches the clean-up deleting a file the call never opened: here one that
  # appears, read-only, while the report is being written.
  skip_on_os("windows")
  probe <- tempfile("report-probe-")
  writeLines("x", probe)
  Sys.chmod(probe, "0444")
  skip_if(file.access(probe, 2L) == 0L, "file permissions are not enforced")

  d <- tempfile("report-first-")
  page <- file.path(d, "report.html")
  expect_error(
    write_first_broken(d, 1L, function(write_lines, lines, file) {
      writeLines("mine", page)
      Sys.chmod(page, "0444")
      write_lines(lines, file)
    }),
    "could not write the report.*no file of this call is left")
  expect_identical(entries_in(d), "report.html")
  expect_identical(readLines(page), "mine")

  # A file the call did open is cut off by then, and still goes.
  d <- tempfile("report-first-")
  script <- file.path(d, "rerun.R")
  dir.create(d)
  write_lines <- richR:::.rich_io_write_lines
  expect_error(
    testthat::with_mocked_bindings(
      richReport(.rp_fq(), d, figures = FALSE),
      # The script appears once the folder has been found empty.
      .report_fill = function(plan, dir, write) {
        writeLines("mine", script)
        write(plan$files[["rerun.R"]], script)
      },
      .rich_io_write_lines = function(lines, file) {
        broken_writes$silent(write_lines, lines, file)
      },
      .package = "richR"
    ),
    "no file of this call is left"
  )
  expect_identical(entries_in(d), character(0))
})

test_that("a folder that cannot be listed is refused", {
  # Catches it being taken for empty, and a file in it written over.
  skip_on_os("windows")
  d <- tempfile("report-unlisted-")
  dir.create(d)
  script <- file.path(d, "rerun.R")
  writeLines("mine", script)
  Sys.chmod(d, "0333")
  on.exit(Sys.chmod(d, "0755"))
  skip_if(file.access(d, 4L) == 0L, "file permissions are not enforced")

  for (overwrite in c(FALSE, TRUE)) {
    expect_error(richReport(.rp_fq(), d, figures = FALSE, overwrite = overwrite),
                 "richReport\\(\\): folder '.*' cannot be read",
                 info = paste("overwrite", overwrite))
  }
  Sys.chmod(d, "0755")
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), "rerun.R")
  expect_identical(readLines(script), "mine")
})

test_that("a link that was already broken is kept when the overwrite fails", {
  # Catches it being left out of the old entries, then deleted as a new one.
  skip_on_os("windows")
  target <- file.path(tempdir(), "not-mounted", "report.html")
  broken <- function() {
    d <- old_report_folder()
    unlink(file.path(d, "report.html"))
    file.symlink(target, file.path(d, "report.html"))
    d
  }
  # Five old entries are moved aside, then five new ones in.
  for (nth in 1:10) {
    info <- paste("rename", nth)
    d <- broken()
    before <- report_state(d)
    message <- tryCatch({
      overwrite_with(d, failing(function(n) n == nth))
      "no error"
    }, error = conditionMessage)
    expect_match(message, "the previous report is unchanged", info = info)
    expect_identical(Sys.readlink(file.path(d, "report.html")), target,
                     info = info)
    expect_identical(report_state(d), before, info = info)
  }
  # A successful overwrite puts the new file in the link's place.
  d <- broken()
  expect_no_warning(write_new(d))
  expect_identical(Sys.readlink(file.path(d, "report.html")), "")
  expect_identical(report_state(d), new_report_state())
  expect_false(file.exists(target))
})

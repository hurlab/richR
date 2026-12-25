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

# Overwrite `d` with `new`; `rename(n, from, to, real)` stands for the nth
# rename and `remove` for the rollback's delete.
overwrite_with <- function(new, d, rename, remove = richR:::.rich_io_remove) {
  real <- richR:::.rich_io_rename
  count <- 0L
  testthat::with_mocked_bindings(
    writeRich(new, d, overwrite = TRUE),
    .rich_io_rename = function(from, to) {
      count <<- count + 1L
      rename(count, from, to, real)
    },
    .rich_io_remove = remove,
    .package = "richR"
  )
}

# What readRich() returns for `x` once written.
as_read <- function(x) {
  d <- tempfile("rich-io-safety-")
  writeRich(x, d)
  readRich(d)
}

temporary_file <- function(d, prefix) {
  files <- list.files(d, all.files = TRUE, full.names = TRUE)
  files[startsWith(basename(files), prefix)]
}

test_that("non-ASCII text survives an overwrite", {
  # Catches the written-completely check counting characters, not bytes, which
  # would refuse every overwrite holding non-ASCII text.
  x <- .fora_reference()
  x@result$Term <- rep_len(c("caf\u00e9 \u03b2-oxidation", "\u65e5\u672c"),
                           nrow(x@result))
  d <- old_result_folder()
  expect_no_error(writeRich(x, d, overwrite = TRUE))
  expect_identical(readRich(d)@result$Term, x@result$Term)
})

test_that("a folder with a manifest reads as the old or the new result at every rename", {
  # Catches the manifest being placed before its tables, or left in place while
  # the old tables are moved aside: what a kill at that moment leaves behind.
  new <- .fora_reference(pvalue = 1)
  second <- as_read(new)
  # NA: every rename works; 6: the second placement fails and is rolled back.
  for (failing in c(NA, 6L)) {
    d <- old_result_folder()
    first <- readRich(d)
    broken <- integer(0)
    tryCatch(
      overwrite_with(new, d, function(n, from, to, real) {
        done <- if (n %in% failing) FALSE else real(from, to)
        if (file.exists(file.path(d, "manifest.json"))) {
          seen <- tryCatch(readRich(d), error = function(e) NULL)
          if (!identical(seen, first) && !identical(seen, second)) {
            broken <<- c(broken, n)
          }
        }
        done
      }),
      error = function(e) NULL
    )
    expect_identical(broken, integer(0), info = paste("failing", failing))
  }
})

test_that("a failed move-aside never deletes an old table", {
  # Catches the rollback taking an old file that was never moved for a new one,
  # as it did when a staged file had vanished.
  d <- old_result_folder()
  first <- readRich(d)
  before <- folder_state(d)
  expect_error(
    overwrite_with(.fora_reference(pvalue = 1), d, function(n, from, to, real) {
      if (n != 2L) return(real(from, to))
      unlink(temporary_file(d, ".writeRich-new-result"))
      FALSE
    }),
    "previous result is unchanged"
  )
  expect_identical(folder_state(d), before)
  expect_identical(readRich(d), first)
})

test_that("old tables are not put back over new files that cannot be deleted", {
  # Catches the new manifest ending up over the old tables, which readRich()
  # accepts: the last rename takes effect but reports failure.
  new <- .fora_reference(pvalue = 1)
  second <- as_read(new)
  d <- old_result_folder()
  before <- folder_state(d)
  expect_error(
    overwrite_with(new, d, function(n, from, to, real) {
      done <- real(from, to)
      done && n != 8L
    }, remove = function(files) 1L),
    "could not all be put back.*\\.writeRich-old-manifest\\.json"
  )
  expect_identical(readRich(d), second)
  expect_true(all(before %in% folder_state(d)))
})

test_that("the old manifest stays back while an old table is not restored", {
  # Catches a folder marked as a result again although a table is still under
  # its temporary name. Rename 6 places the second new file, rename 8 is the
  # rollback of the tested table.
  d <- old_result_folder()
  before <- folder_state(d)
  expect_error(
    overwrite_with(.fora_reference(pvalue = 1), d, function(n, from, to, real) {
      if (n %in% c(6L, 8L)) FALSE else real(from, to)
    }),
    "could not all be put back.*\\.writeRich-old-tested\\.tsv"
  )
  expect_false(file.exists(file.path(d, "manifest.json")))
  expect_error(readRich(d), "no manifest.json")
  expect_true(all(before %in% folder_state(d)))
})

test_that("a lost old file is never reported as an unchanged result", {
  # Catches the message claiming the previous result is there when its manifest
  # or one of its tables no longer is.
  for (lost in c("manifest", "tested")) {
    d <- old_result_folder()
    expect_error(
      overwrite_with(.fora_reference(pvalue = 1), d, function(n, from, to, real) {
        if (n != 5L) return(real(from, to))
        unlink(temporary_file(d, paste0(".writeRich-old-", lost)))
        FALSE
      }),
      "could not all be put back", info = lost
    )
    expect_false(file.exists(file.path(d, "manifest.json")), info = lost)
  }
})

test_that("an interrupt during the swap waits until the swap is finished", {
  # Catches the renames or the clean-up being cut short, which leaves a folder
  # with no manifest or with leftover files.
  skip_on_os("windows")  # pskill() cannot send an interrupt there
  # A busy wait: R acts on a pending interrupt here unless it is suspended,
  # while Sys.sleep() would be cut short either way.
  wait <- function() {
    start <- Sys.time()
    while (as.numeric(Sys.time() - start, units = "secs") < 0.1) NULL
  }
  # A process started with SIGINT ignored, such as a background job of a
  # non-interactive shell, cannot be interrupted at all.
  skip_if_not(tryCatch({
    tools::pskill(Sys.getpid(), tools::SIGINT)
    wait()
    FALSE
  }, interrupt = function(e) TRUE), "SIGINT is ignored in this process")
  new <- .fora_reference(pvalue = 1)
  second <- as_read(new)
  d <- old_result_folder()
  seen <- tryCatch(
    {
      overwrite_with(new, d, function(n, from, to, real) {
        if (n == 3L) {
          tools::pskill(Sys.getpid(), tools::SIGINT)
          wait()
        }
        real(from, to)
      })
      wait()
      "no interrupt"
    },
    interrupt = function(e) "interrupted"
  )
  expect_identical(seen, "interrupted")
  expect_identical(readRich(d), second)
  expect_identical(sort(list.files(d, all.files = TRUE, no.. = TRUE)),
                   c("detail.tsv", "keep.txt", "manifest.json", "result.tsv",
                     "tested.tsv"))
})

# The first write, into a new or empty folder.

# Write `x` into `d` while the `nth` file write is replaced by `broken`.
write_with_broken_write <- function(x, d, nth, broken,
                                    remove = richR:::.rich_io_remove) {
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  testthat::with_mocked_bindings(
    writeRich(x, d),
    .rich_io_write_lines = function(lines, file) {
      count <<- count + 1L
      if (count == nth) broken(write_lines, lines, file) else write_lines(lines, file)
    },
    .rich_io_remove = remove,
    .package = "richR"
  )
}

test_that("a first write that is not complete stops and leaves no result", {
  # Catches a truncated table or manifest being accepted, with only a warning or
  # nothing, and partial files being left in the folder.
  # result.tsv, tested.tsv, detail.tsv, manifest.json
  for (kind in names(broken_writes)) {
    for (nth in 1:4) {
      info <- paste(kind, "write", nth)
      d <- tempfile("rich-io-first-")
      expect_error(
        write_with_broken_write(.fora_reference(), d, nth, broken_writes[[kind]]),
        "writeRich\\(\\): could not write.*no file of this call is left",
        info = info)
      expect_identical(list.files(d, all.files = TRUE, no.. = TRUE),
                       character(0), info = info)
      expect_error(readRich(d), "readRich", info = info)
    }
  }
})

test_that("a failed first write removes only what it wrote", {
  # Catches the clean-up removing the folder the caller made, or a file that
  # appeared in it while the result was being written.
  d <- tempfile("rich-io-first-")
  dir.create(d)
  expect_error(
    write_with_broken_write(.fora_reference(), d, 2L,
                            function(write_lines, lines, file) {
      writeLines("user notes", file.path(d, "keep.txt"))
      broken_writes$silent(write_lines, lines, file)
    }),
    "writeRich"
  )
  expect_true(dir.exists(d))
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), "keep.txt")
  expect_identical(readLines(file.path(d, "keep.txt")), "user notes")
})

test_that("an interrupted first write leaves no partial files", {
  # Catches the clean-up running only for errors: an interrupt is not one, and a
  # truncated table would stay behind.
  d <- tempfile("rich-io-first-")
  seen <- tryCatch(
    write_with_broken_write(.fora_reference(), d, 2L,
                            function(write_lines, lines, file) {
      write_lines(lines[1L], file)
      signalCondition(structure(list(), class = c("interrupt", "condition")))
    }),
    interrupt = function(e) "interrupted"
  )
  expect_identical(seen, "interrupted")
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), character(0))
})

test_that("a first write that cannot be cleaned up names the files left", {
  # Catches the message claiming the folder is clean when it is not.
  d <- tempfile("rich-io-first-")
  message <- tryCatch(
    write_with_broken_write(.fora_reference(), d, 2L, broken_writes$silent,
                            remove = function(files) 1L),
    error = conditionMessage
  )
  expect_match(message, "could not be removed: result.tsv, tested.tsv")
  expect_false(grepl("no file of this call", message))
  expect_false(file.exists(file.path(d, "manifest.json")))
})

test_that("a first write of non-ASCII text succeeds quietly", {
  # Catches the written-completely check counting characters, not bytes.
  x <- .fora_reference()
  x@result$Term <- rep_len(c("caf\u00e9 \u03b2-oxidation", "\u65e5\u672c"),
                           nrow(x@result))
  d <- tempfile("rich-io-first-")
  expect_no_condition(out <- withVisible(writeRich(x, d)))
  expect_identical(out, list(value = d, visible = FALSE))
  expect_identical(readRich(d)@result$Term, x@result$Term)
})

test_that("a failed first write keeps a file it could not open", {
  # Catches the clean-up deleting a file the call never opened: here one that
  # appears, read-only, while the result is being written.
  skip_on_os("windows")
  probe <- tempfile("rich-io-probe-")
  writeLines("x", probe)
  Sys.chmod(probe, "0444")
  skip_if(file.access(probe, 2L) == 0L, "file permissions are not enforced")

  # Another file appears under the name of the second one the call writes.
  appears <- function(d, mode, then) {
    function(write_lines, lines, file) {
      other <- file.path(d, "tested.tsv")
      writeLines("mine", other)
      Sys.chmod(other, mode)
      then(write_lines, lines, file)
    }
  }
  whole <- function(write_lines, lines, file) write_lines(lines, file)

  d <- tempfile("rich-io-first-")
  expect_error(
    write_with_broken_write(.fora_reference(), d, 1L,
                            appears(d, "0444", whole)),
    "could not write the result.*no file of this call is left")
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), "tested.tsv")
  expect_identical(readLines(file.path(d, "tested.tsv")), "mine")

  # A file the call did open is cut off by then, and still goes.
  d <- tempfile("rich-io-first-")
  write_lines <- richR:::.rich_io_write_lines
  count <- 0L
  expect_error(
    testthat::with_mocked_bindings(
      writeRich(.fora_reference(), d),
      .rich_io_write_lines = function(lines, file) {
        count <<- count + 1L
        if (count == 1L) {
          appears(d, "0644", whole)(write_lines, lines, file)
        } else {
          broken_writes$silent(write_lines, lines, file)
        }
      },
      .package = "richR"
    ),
    "no file of this call is left"
  )
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), character(0))
})

test_that("a folder that cannot be listed is refused", {
  # Catches it being taken for empty, and a file in it written over.
  skip_on_os("windows")
  d <- tempfile("rich-io-unlisted-")
  dir.create(d)
  table <- file.path(d, "result.tsv")
  writeLines("mine", table)
  Sys.chmod(d, "0333")
  on.exit(Sys.chmod(d, "0755"))
  skip_if(file.access(d, 4L) == 0L, "file permissions are not enforced")

  for (overwrite in c(FALSE, TRUE)) {
    expect_error(writeRich(.fora_reference(), d, overwrite = overwrite),
                 "writeRich\\(\\): folder '.*' cannot be read",
                 info = paste("overwrite", overwrite))
  }
  Sys.chmod(d, "0755")
  expect_identical(list.files(d, all.files = TRUE, no.. = TRUE), "result.tsv")
  expect_identical(readLines(table), "mine")
})

test_that("a link that was already broken is kept when the overwrite fails", {
  # Catches it being left out of the old files, then deleted as a new one.
  skip_on_os("windows")
  new <- .fora_reference(pvalue = 1)
  target <- file.path(tempdir(), "not-mounted", "tested.tsv")
  broken <- function() {
    d <- old_result_folder()
    unlink(file.path(d, "tested.tsv"))
    file.symlink(target, file.path(d, "tested.tsv"))
    d
  }
  # Four old files are moved aside, then four new ones in.
  for (nth in 1:8) {
    info <- paste("rename", nth)
    d <- broken()
    before <- folder_state(d)
    message <- tryCatch({
      overwrite_with_failing_rename(new, d, function(n) n == nth)
      "no error"
    }, error = conditionMessage)
    expect_match(message, "previous result is unchanged", info = info)
    expect_identical(Sys.readlink(file.path(d, "tested.tsv")), target,
                     info = info)
    expect_identical(folder_state(d), before, info = info)
  }
  # When nothing can be moved back, the link is named with the other old files.
  expect_error(
    overwrite_with_failing_rename(new, broken(), function(n) n >= 5L),
    "[.]writeRich-old-tested[.]tsv-")
  # A successful overwrite puts the new file in the link's place.
  d <- broken()
  expect_no_warning(writeRich(new, d, overwrite = TRUE))
  expect_identical(Sys.readlink(file.path(d, "tested.tsv")), "")
  expect_identical(sort(list.files(d, all.files = TRUE, no.. = TRUE)),
                   c("detail.tsv", "keep.txt", "manifest.json", "result.tsv",
                     "tested.tsv"))
  expect_identical(readRich(d), as_read(new))
  expect_false(file.exists(target))
})

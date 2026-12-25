# The ways a write goes wrong: what a full disk does, which is a short file with
# no condition at all or with only a warning from close(), or an error.
broken_writes <- list(
  silent = function(write_lines, lines, file) {
    write_lines(utils::head(lines, -1L), file)
  },
  warning = function(write_lines, lines, file) {
    write_lines(lines, file)
    warning("Problem closing connection:  No space left on device")
  },
  error = function(write_lines, lines, file) {
    write_lines(lines[1L], file)
    stop("simulated write failure")
  }
)

# git's build settings for FreePascalOS (copied into the source tree as
# config.mak; the compiler, the libraries and the platform's name
# (uname_S=FreePascalOS, so that none of config.mak.uname's sections
# for the build machine's own system apply) come from the make command
# line in port.toml). What the C library (mlibc) has is listed here.

prefix = /usr/local
gitexecdir = libexec/git-core
template_dir = share/git-core/templates
sysconfdir = /usr/local/etc

# Not wanted on the system: Rust (optional until git 3.0), the Perl,
# Python and Tcl/Tk parts (add -i/-p's old Perl version is gone, the
# interactive add is in C), translations (no libintl), expat (only
# WebDAV push over dumb HTTP needs it), OpenSSL (imap-send goes through
# libcurl).
NO_RUST = YesPlease
NO_PERL = YesPlease
NO_PYTHON = YesPlease
NO_TCLTK = YesPlease
NO_GETTEXT = YesPlease
NO_EXPAT = YesPlease
NO_OPENSSL = YesPlease

# What mlibc has.
HAVE_ALLOCA_H = YesPlease
HAVE_PATHS_H = YesPlease
HAVE_DEV_TTY = YesPlease
HAVE_CLOCK_GETTIME = YesPlease
HAVE_CLOCK_MONOTONIC = YesPlease
HAVE_GETDELIM = YesPlease
HAVE_SYSINFO = YesPlease
CSPRNG_METHOD = getentropy
# regexec without REG_STARTEND: git's own regex.
NO_REGEX = NeedsStartEnd
# fopen() of a folder may succeed; git checks.
FREAD_READS_DIRECTORIES = UnfortunatelyYes

# The system shell runs git's few shell scripts, hooks and ! aliases.
SHELL_PATH = /bin/sh

# The editor for commit messages, tags, rebase -i and the rest when
# neither GIT_EDITOR, core.editor, VISUAL nor EDITOR names one: nano
# (ports/editors/nano, a run dependency of the port); the system has no
# vi.
DEFAULT_EDITOR = nano

# The commands in libexec/git-core as symbolic links to git (a package
# has no hard links), and no dashed built-ins beyond the ones remote
# sides run (git-upload-pack, git-receive-pack, git-upload-archive).
INSTALL_SYMLINKS = YesPlease
NO_INSTALL_HARDLINKS = YesPlease
SKIP_DASHED_BUILT_INS = YesPlease

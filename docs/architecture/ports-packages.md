# Ports and packages

<!-- summary: The ports system and pkg -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Ports and packages

Software from elsewhere comes to the system as **ports**, as on
FreeBSD: a tree of descriptions (`ports/CATEGORY/NAME/port.toml`), each
with the patches that make the software build and work here and files
of its own, built on the build machine by `scripts/ports.py` into
**packages**, which **pkg** installs, checks and removes on the system.
`ports/README.md` is the reference for port.toml, the commands and the
package format; this section is how the parts fit.

```
  build machine                                    the system
  ports/CATEGORY/NAME/port.toml, patches/, files/
        |  scripts/ports.py (scripts/portstool/)
        v
  fetch -> verify -> extract -> patch -> configure -> build -> stage -> package
        |                                                       |
  DISTDIR (~/Downloads/sources)            build/ARCH/ports/packages/*.pkg.tar.zst
                                                   |          |
                         install-to-image (image.list)    repo DIR --key
                                   |                          |  INDEX, INDEX.sig
                     build/ARCH/ports/image-root     HTTP(S) or a folder
                                   |                          |
                     system disk: /usr/local,        pkg update / install NAME
                     /var/db/pkg, /var/cache/pkg     pkg install FILE, remove,
                                                     verify, which, upgrade ...
```

**The prefix.** Ported software lives under `/usr/local` and nowhere
else (staging refuses anything outside it): the base system owns `/bin`,
`/lib`, `/app` and `/etc` and is replaced as a whole, so no package can
overwrite or break it, and replacing the base leaves packages alone;
`/usr/local` is also every build system's default. `/usr/local/bin` is
on the default PATH everywhere it is set (the kernel's first process,
`sh`, logins, the service manager's services, line completion,
`FindProgramPath`), and the program loader looks for libraries in
`/usr/local/lib` after `/lib` (see "Executables and shared libraries").

**The tool** is Python (it drives the build machine's own tools, and
Python's standard library reads TOML, tar in every compression, zip and
HTTP), split by concern under `scripts/portstool/`:

```
  cli.py          the commands; phases.py  PortBuild: phases, cookies, fingerprint
  portfile.py     Port: port.toml read, schema-checked, defaults, options, flavours
  schema.py       a JSON Schema subset, over ports/port.schema.json
  licenses.py     SPDX expressions against ports/licenses.txt
  tree.py         PortsTree: find, provider, search;  resolver.py  build order, cycles
  versions.py     version order and dependencies (as Pkg.Versions)
  fetch.py        download with mirrors, SHA-256, gpgv or Ed25519 signatures
  extract.py      archives unpacked safely;  patching.py  patch -pN, makepatch
  context.py      the clean environment and ${VARIABLES};  logs.py  a log per port
  toolchain.py    the C cross toolchain, meson cross files, cmake toolchain
                  files, the Free Pascal settings make writes
  builders/       autotools, meson, cmake, make, fpc, custom (and none)
  stage.py        the stage completed, tidied, checked, listed
  manifest.py     +MANIFEST;  package.py  writing and reading packages
  database.py     /var/db/pkg on a root;  image.py  install-to-image
  repository.py   INDEX and INDEX.sig;  ed25519.py  RFC 8032 in Python
```

A phase runs every phase before it that has not run; each leaves a
cookie in `build/ARCH/ports/NAME/.cookies`, and a fingerprint of the
port's folder (with the options, and for Pascal ports the runtime
library and libsystem it links against) sends a changed port back to
extract. Builds are reproducible: an environment of PATH and what the
tool sets (LC_ALL=C, TZ=UTC, SOURCE_DATE_EPOCH from the port's last
commit), a fresh stage, normalized permissions and times, sorted tar
members owned by 0:0, a fixed Zstandard level. A port that needs what
this machine lacks (the C toolchain, cmake, a host tool, another
architecture) is skipped, not failed, so `make ports` and the system
disk build work before the C toolchain exists.

**C ports** use the cross toolchain of `make c-toolchain`
(`build/toolchain/TRIPLET/bin/TRIPLET-gcc`, TRIPLET
`x86_64-freepascalos` or `aarch64-freepascalos`, with mlibc in
`build/sysroot/ARCH`). Each port builds against a sysroot of its own:
the toolchain's, hard linked, with the packages of its build
dependencies unpacked into it, pkg-config pointed there
(`PKG_CONFIG_SYSROOT_DIR`, `PKG_CONFIG_LIBDIR`). autotools gets
`--host=TRIPLET --build=... --prefix=/usr/local`, meson a cross file
(host_machine system `freepascalos`), cmake a toolchain file. zlib,
lua, sqlite3 and bash are committed with checksums verified against
upstream (zlib's and bash's signatures with the keys in their folders)
and status "untested" until the toolchain exists.

**Pascal ports** are compiled exactly as userland.mk compiles a /bin
program: make writes the build's compiler, USER_FLAGS, runtime and
library folders and link flags into `build/ARCH/user/ports-fpc.settings`
(`make ports-fpc-settings`, `ports/ports.mk`), and the fpc builder links
each program with `si_prc.o` against libsystem, libcryptography,
libcoreutils and the libraries the port names. hello is built from the
port's own files; ptop comes from the Free Pascal 3.2.2 source release
(fcl-base's CustApp and bufstream compiled in from the same tree) with
one patch, made with makepatch, that lets it read standard input and
write standard output; it is checked on the system (x86-64), installed
from a signed repository over HTTP.

**git, curl and OpenSSL** (`ports/devel/git`, `ports/net/curl`,
`ports/security/openssl`) are on the system disk. OpenSSL is the 3.5
long-term support series (security fixes until April 2030), built with
its own Configure for `linux-x86_64` or `linux-aarch64` (the system's
ELF and threads are Linux's; the `__linux__` code - getauxval,
getrandom by syscall, AF_ALG, kernel TLS - stays out, getentropy seeds
it), shared, without async jobs (no makecontext in mlibc). curl's
OpenSSL backend is its most complete and most used one (mbedTLS and
wolfSSL would be smaller), and the openssl command comes with it.
**One list of trusted roots**: curl is configured with
`--with-ca-bundle=/etc/ssl/certs/ca-certificates.crt`, the Mozilla
bundle libtls, wget and the browser read, and OpenSSL's own defaults
(`OPENSSLDIR` = `/usr/local/etc/ssl`) are links to it (`cert.pem`) and
to `/etc/ssl/certs` (`certs`); git's https goes through libcurl and so
the same file. curl has HTTP/1.1 only (no nghttp2), no IDN, public
suffix list, brotli, zstd or LDAP. git (2.56) is built with its own
Makefile, `uname_S=FreePascalOS` on the command line so that none of
`config.mak.uname`'s build machine sections apply and
`files/config.mak` naming what mlibc has (getdelim, sysinfo,
getentropy as the CSPRNG, git's own regex for want of `REG_STARTEND`,
`/bin/sh` as the shell); without Rust, Perl, Python, Tcl/Tk, gettext
and expat, so send-email, svn, p4, cvs, gitk, git gui, translations and
WebDAV push over dumb HTTP are not there (the interactive add is C now).
The commands in `libexec/git-core` are symbolic links (a package has no
hard links), the remote helpers `git-remote-http`, `-https`, `-ftp`,
`-ftps` among them. ssh remotes use the system's `ssh`, which takes
git's `-p PORT`, `-o SendEnv=GIT_PROTOCOL` (an unknown option is
accepted) and passes standard input and output through as pipes. The
default editor is nano (`DEFAULT_EDITOR` in `files/config.mak`, nano a
run dependency of git; below). Installed: OpenSSL 10.5 MiB, curl 1.5 MiB, git 24.3 MiB
(packages 2.9, 0.5 and 3.6 MiB). What git needed of the system itself:
scripts run through their `#!` interpreter (the kernel's
`Processes.InterpreterScripts`, for hooks, `curl-config` and git's
shell helpers), and the shell's `.` searching PATH and taking a
`${...}` with blanks and quotes as one word (`git-sh-setup`,
`git-submodule`). `make git-test` (`scripts/test-git.py`, KVM, part of
`make test`) boots the system in text mode with a second disk holding
a test CA, while the build machine serves a repository made with its
own git over smart HTTP (`git http-backend` behind the script's CGI
server), HTTPS (a certificate for 10.0.2.2 from the test CA), dumb
HTTP and `git daemon`; in the guest it runs `pkg test` and `pkg
verify` of the three, curl over http and https (an unknown CA
refused), then git: init, add, commit, status, diff, log, show,
branches, a fast-forward and a real merge, a conflict resolved,
rebase, stash, tags, revert, reset, grep, blame, fsck and gc; clones by
path and file://, push to a bare repository, fetch and pull; a
pre-commit hook, submodules and a `!` alias; clone, push, fetch and
pull over http, https (refused without the CA), dumb http and git://
(the pushes checked on the build machine); and over ssh to the guest's
own sshd with a key from the system's ssh-keygen, by an scp-like
address and by `ssh://host:port/path`.

**nano and ncurses** (`ports/editors/nano`, `ports/devel/ncurses`) are
on the system disk: GNU nano 9.4, the terminal text editor and git's
editor, on ncurses 6.6. ncurses is built with its own configure (one
patch: shared libraries for `freepascalos*` as for Linux), wide
characters only (`libncursesw`, `panelw`, `menuw`, `formw`, pkg-config
files, headers in `include/ncursesw`), with its programs (`tic`,
`infocmp`, `tput`, `tset`/`reset`, `clear`, `toe`, `tabs`). The terminal
descriptions are compiled on the build machine by a `tic` built from
the same sources, into `/usr/local/share/terminfo` (symbolic links for
aliases): `console`, the system's own (below), and from ncurses'
`terminfo.src` the terminals a user or an ssh client is likely to be -
dumb, ansi, vt100/102/220, linux, xterm (Backspace DEL, as Linux
distributions build it), xterm-256color and kin, screen, tmux, rxvt,
alacritty, foot, kitty, ghostty, st, putty, konsole, gnome, vte,
wezterm, iterm2, ms-terminal, mintty, contour. **`TERM=console`** is
what every program the system starts is told (the kernel's first
process, logins, services, the terminal window inherits it), so
`files/console.terminfo` describes what both the kernel's framebuffer
console and the terminal window (Terminal.Emulator) carry out: cursor
addressing and movement, erasing, eight colours, reverse video, the
alternate screen and cursor visibility (the framebuffer console ignores
those two), wrapping held at the margin (xenl) and the keys both send;
no `ind`, scrolling region or insert/delete line (the framebuffer
console scrolls a quarter screen at a time), so curses redraws instead,
and no `ht` (the framebuffer console's tab writes spaces). A line feed
also returns to the first column on every terminal of the system, which
ncurses copes with (it never moves down with a line feed). Over ssh
the client's own TERM (xterm-256color ...) comes with the session.
nano is built without translations (no gettext) or libmagic, with its
bundled gnulib regular expressions; its syntax files are in
`/usr/local/share/nano` (with `pascal.nanorc` of the port's own) and
`/usr/local/etc/nanorc` includes them. What it needed of the system
(docs/architecture/terminals.md, "Full-screen programs"): termios's
`ICRNL` mapped onto `ConsoleModeKeepReturn` in the C library (nano reads
Enter as the carriage return; a line feed is Ctrl+J, Justify), `VMIN`
and `VTIME` onto the read limits, `TCSAFLUSH` and `tcflush` throwing
typed input away, SIGWINCH sent to the foreground group when a
terminal's size changes, the ssh client's raw mode passing Enter on as
a carriage return (it sent a line feed, which nano over ssh read as
Ctrl+J), reverse video on the framebuffer console, and the terminal
window's application cursor keys and bracketed paste. C programs get
the C.UTF-8 locale (`LANG=C.UTF-8` in every environment the system
makes; docs/architecture/c-library.md, "Locales"), so nano shows UTF-8
text as characters, not escapes. Installed: ncurses 1.4 MiB, nano 0.8
MiB (packages 0.36 and 0.25 MiB). `make git-test` drives nano over the
serial line: `git commit` without `-m` opens it on the console, a
message is typed, written out (Ctrl+O, Enter) and nano left (Ctrl+X),
and the commit has that message; a file is edited with search, cut and
paste, an arrow key and undo; and `git commit` runs in nano over the
system's ssh with a pseudo-terminal (`ssh -t`) whose size changes to 20
by 60 while nano runs, which nano takes (SIGWINCH) and draws itself
again at.

**Vim** (`ports/editors/vim`) is on the system disk: Vim 9.2.1563 (Vim
tags every patch; the newest tag of the 9.2 release, GitHub's archive of
the tag, its commit checked against the signed tag), for the terminal
only - no GUI, X11 or Wayland, no Perl, Python, Ruby, Lua, Tcl or
MzScheme, no translations, libsodium or sound - with the huge feature
set otherwise (`:terminal` on pseudo-terminals, channels, timers,
Vim9 script). Its configure cannot run test programs in a cross build,
so their answers for this system are given as cache variables
(`vim_cv_*`); `vim.h` asks for X/Open 7 and the default interfaces on
Linux alone, so `-D_XOPEN_SOURCE=700 -D_DEFAULT_SOURCE` give mlibc's
`strptime` and `mkdtemp` here too; the screen is ncurses' terminfo
library. No patches. `vi`, `ex`, `view`, `rview`, `rvim` and `vimdiff`
are links to `vim` (`vi` made by the port, the rest by Vim's install),
with `vimtutor` and `xxd`; the runtime files are in
`/usr/local/share/vim/vim92` (syntax, filetype plugins, indent, colours,
the help with its tags, spell files, the tutor; Pascal's syntax,
filetype plugin and indent are Vim's own), and the system vimrc,
`/usr/local/share/vim/vimrc` (`files/vimrc`), keeps Vim in UTF-8 (even
under a locale the system lacks), takes DOS line ends, and turns on
`backspace=indent,eol,start`, the ruler and `showcmd`; a user without a
vimrc of their own gets Vim's `defaults.vim` after it. What it needed of
the system: `sysconf(_SC_SIGSTKSZ)` and `_SC_MINSIGSTKSZ` in the C
library (its alternate signal stack; mlibc wrote "not implemented" on
the terminal at every start) and the C.UTF-8 locale; the rest (raw
keys with Enter as a carriage return, the read limits, poll on the
terminal, SIGWINCH, pseudo-terminals) came with nano's. nano stays git's
default editor. Installed: 38 MiB (package 8 MiB). `make editors-test`
types `vi` on the serial console (insert, a search, `dd` and `p`, an
undo, `:wq`, the file checked byte for byte), runs `git -c
core.editor=vim commit`, shows a UTF-8 file in vim (without a vimrc:
the encoding from the locale) and nano, and runs vim over the system's
ssh (`ssh -t`) with the session's terminal made 20 by 60 while it runs
(vim draws itself again within it) before saving.

**Packages** are `NAME-VERSION[_REVISION]-ARCH.pkg.tar.zst`: a pax tar
compressed with Zstandard whose first member is `+MANIFEST` (name,
version, origin, architecture, prefix, summary, SPDX licence,
dependencies, provides, conflicts, scripts, test commands, licence
files, then a `dir`, `file MODE SIZE SHA256 PATH` or `link PATH TARGET`
line per path), then `+DESC`, the scripts, and the payload. libarchive
reads tar.zst for pkg (and tar.xz; see "Archives").

**On the system disk.** `ports/image.list` names the ports the disk
carries installed (a line `PORT with OTHER` only when OTHER's package
could be built, for data that is no use without a program): `make
system-disk` builds their packages and their run dependencies, `install-to-image` installs them into
`build/ARCH/ports/image-root` with their `/var/db/pkg` entries (pkg
treats them like any other package; their install scripts do not run),
adds `pkg-selftest`'s package to `/var/cache/pkg` for coretest, and
`scripts/make-system-disk.sh` copies the folder onto the disk with
empty `/var/db/pkg`, `/var/cache/pkg` and `/etc/pkg/keys`.

**Non-commercial licences.** `ports/licenses.txt` marks a few licences
`noncommercial` (free to copy and hand out, sources and binaries, but
not to sell: some emulators'). Lint allows them; `licenses.is_noncommercial`
expands a port's SPDX expression into its choices (`A OR (B AND C)` is
{A} or {B, C}) and is true when every choice takes one in. Such a port
is a package only: `install-to-image` refuses it before building
anything when image.list names it, a port there needs it to run or it
goes with one, and `install_package_file` refuses its package too, so
neither the system disk nor a release image (built the same way) can
carry it. ports-test checks the refusal.

### pkg

`pkg` (`userland/commands/pkg/pkg.pas`, units `userland/commands/pkg/Pkg.*`) installs
package files and packages from repositories, and removes, describes,
lists, finds (`which`), verifies, searches, updates, upgrades and tests
them. It links libarchive (tar.zst), libhttp (repositories),
libcryptography (SHA-256, Ed25519) and libsystem.

```
  pkg.pas           the command line, the lock
  Pkg.Commands      install, remove, info, list, which, verify, search, update,
                    upgrade, test over a context
  Pkg.Installer     one install or upgrade as a transaction
  Pkg.Remover       removal;  Pkg.Verification  an installed package checked
  Pkg.Repositories  /etc/pkg/repositories, INDEX fetched and its signature
                    checked, packages fetched and checked
  Pkg.Database      /var/db/pkg;  Pkg.Archives  a package file opened and checked
  Pkg.Manifests  Pkg.Index  Pkg.Versions  Pkg.Hashing  Pkg.Paths
  Pkg.Context       root, database, messages, and two services:
  Pkg.System        ... the system's: scripts by /bin/sh, URLs by libhttp
  Pkg.FileSystem    links, modes, renames, the lock (libsystem, or the host's)
```

**The database** is a folder per installed package,
`/var/db/pkg/NAME/`: `+MANIFEST` as it came in the package, `+DESC`,
the removal scripts, and `+INSTALLED` (`installed UNIXTIME`, `automatic
yes|no`: installed only as a dependency). An entry is written into a
temporary folder and renamed into place. `pkg -r ROOT` (or `PKG_ROOT`)
works on another root. Commands that change anything hold an exclusive
lock on `/var/db/pkg/.lock`.

**Installing** is a transaction (`Pkg.Installer`):

1. Checks before anything is touched: the architecture; the version
   against what is installed (the same or an older one is refused
   without `-f`); every dependency installed (a version requirement is
   checked against the package of that name; another package providing
   the name meets it); no conflicting package either way; no path that
   belongs to another package, is a folder, or (without `-f`) is there
   and belongs to no package.
2. The pre-install script (a failure stops it).
3. Staging: every file unpacked beside its place as `NAME.pkg-new`,
   its size and SHA-256 checked against the manifest while it is
   written, its mode set; links made the same way; the manifest's
   folders made. A failure removes everything staged and the folders
   made for it.
4. Commit: an existing file is moved aside to `NAME.pkg-old` and the
   staged one renamed into place; a failed rename puts back everything
   committed so far (and removes the staging).
5. The files of the previous version that the new one lacks are
   removed, the `.pkg-old` copies deleted, the database entry written,
   and the post-install script run (its failure is only reported).

A package named instead of a file comes from the repositories: the
newest version for this architecture in the cached indexes (a package
of that name before one that only provides it), its missing
dependencies installed first as automatic ones, each fetched into
`/var/cache/pkg` and used only when its size and SHA-256 are the
index's (a cached copy that matches is not fetched again). `pkg
upgrade` installs every newer version the indexes have (upgrades keep
whether a package was automatic).

**Removing** refuses a package another installed package needs (unless
that one goes in the same command, or `-f`), runs the pre-remove script
(a failure stops it), removes its files and links (saying which had
changed since they were installed), its folders left empty (deepest
first, never the prefix's own `bin`, `lib`, `share`, ...), its
database entry, then runs the post-remove script. **verify** checks
every folder, file (size, SHA-256, permissions) and link of a package,
and its dependencies. **Scripts** run as `/bin/sh FILE` with
`PKG_NAME`, `PKG_VERSION`, `PKG_ROOT` and `PKG_PREFIX` set; `pkg test`
runs a package's test lines the same way.

**Repositories** (`/etc/pkg/repositories`, `NAME URL [key=PATH |
signature=none]`): `pkg update` fetches `URL/INDEX` and `URL/INDEX.sig`
(http and https through libhttp with the system's certificates, or
`file:///path` and plain paths), checks the Ed25519 signature with
`/etc/pkg/keys/NAME.pub` (`ed25519 HEX`; refused without a key unless
`signature=none`), parses the index and only then replaces the cached
one in `/var/cache/pkg/repos/NAME/`. `scripts/ports.py repo DIR --key
SECRET` writes both on the build machine (`make ports-repo`).

**Tests.** `make ports-test` (tools/PortsTest, Python unittest) checks
the tool: port.toml and the schema, licences, versions, the resolver,
extraction, patches and makepatch, manifests, packages (layout, byte
for byte reproducibility, damaged ones found), install-to-image,
repositories, Ed25519 against RFC 8032 and OpenSSL, and whole builds
through `scripts/ports.py` in a ports tree of its own, including
autotools, meson and cmake cross builds with the build machine's gcc behind
x86_64-freepascalos names and a build dependency unpacked into the
sysroot, the skip without a toolchain, signatures, and refusals.
`make pkg-test` (tools/PkgTest) builds pkg's units on the host (all but
`Pkg.System`, with the host's Unix calls in `Pkg.FileSystem` and
`Archive.FileSystem`) over packages, an index and an image database
that `make-fixtures.py` makes with the ports tool: versions in the
ports tool's order, manifests, indexes, archives, then install,
refusals that change nothing (the same version, a file of another
package, an unmet version, a conflict, another architecture, a damaged
package, a failing pre-install script), forcing over a file of no
package, an upgrade, verify finding changes, which, info, list, and
removal leaving nothing; and repositories over file:// (update, search,
install by name with a dependency, a damaged cached package fetched
again, a bad signature and a missing key refused). coretest installs
`pkg-selftest` from `/var/cache/pkg`, checks its files, link, scripts
and test line, verifies it, sees two refusals and a changed file, and
removes it, leaving `hello` alone.

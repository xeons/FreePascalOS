# The SSH server

<!-- summary: sshd -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The SSH server

`sshd` lets another machine log in, run commands and copy files with a
stock OpenSSH client (`ssh`, `scp`, `sftp` of OpenSSH 9 and later); the
use in mind is a Raspberry Pi 4 run from a Linux PC. The protocol is in
**libssh** (`userland/lib/ssh`, libsystem <- libcryptography <- libssh),
the server program in `userland/system/sshd`, the SFTP subsystem in
`userland/system/sftp-server`, the client programs `ssh`, `ssh-keygen` and
`ssh-add` in `userland/commands/ssh` and `userland/commands/networking`
(the client's units beside `ssh.pas`).

**libssh** is both sides. Its protocol units do no input or output:
bytes go in, bytes and messages come out, so the host test drives them
from memory (and its client against its server) as the programs drive
them from sockets. A few units on top do input and output for both
programs (`Ssh.HandleWriters`, `Ssh.SocketChannels`,
`Ssh.AgentChannels`); the host test leaves them out.

| Unit | What it is |
|---|---|
| `Ssh.Wire` | byte, boolean, uint32, uint64, string, mpint, name-list (RFC 4251); `TSshReader` raises `ESshProtocolError` on short or bad data; byte strings are plain `string`s |
| `Ssh.PacketCiphers`, `Ssh.ChaChaPolyCipher`, `Ssh.AesGcmCipher`, `Ssh.CipherSuites` | what protects a direction: plain, `chacha20-poly1305@openssh.com` (two ChaCha20 keys, the length encrypted apart, Poly1305 over both; the original 64-bit nonce ChaCha20 is the IETF one with nonce 00000000 \|\| sequence number), `aes256-gcm@openssh.com` and `aes128-gcm@openssh.com` (RFC 5647: the length as additional data, the invocation counter in the nonce) |
| `Ssh.PacketLayer` | the binary packet protocol (RFC 4253 section 6): random padding of 4 or more bytes to whole blocks (the length left out for the authenticated ciphers), 32-bit sequence numbers, packets up to 256 KiB, counts for rekeying |
| `Ssh.Algorithms` | KEXINIT made and read; for each kind the client's first choice the server has, worked out the same on both sides |
| `Ssh.KeyExchange`, `Ssh.KeyExchangeMethods` | X25519 key pairs; the methods both ways: curve25519-sha256 (RFC 8731, K an mpint) and mlkem768x25519-sha256 (draft-ietf-sshm-mlkem-hybrid-kex: C_INIT = ML-KEM-768 encapsulation key \|\| X25519 key, S_REPLY = ciphertext \|\| X25519 key, K = SHA-256(ML-KEM secret \|\| X25519 secret) as a string); the exchange hash and the keys derived from K and H (RFC 4253 section 7.2) |
| `Ssh.HostKeys`, `Ssh.KeyFiles` | host keys `ssh-ed25519` and `ecdsa-sha2-nistp256`: blobs, signatures, new keys; OpenSSH's unencrypted private key format (`openssh-key-v1`) |
| `Ssh.PublicKeys` | client keys (`ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`) and their signatures (`rsa-sha2-256`/`512`, not SHA-1 `ssh-rsa`), authorized_keys lines, SHA256 fingerprints |
| `Ssh.Transport` | what both sides' transports share: version lines, KEXINIT each way, NEWKEYS and the keys put to use, strict kex, rekeying, held messages, the transport's own messages |
| `Ssh.ClientTransport` | the client's half of each method, the host key's signature over H checked and the key handed to the program (`OnHostKey`: known_hosts), EXT_INFO read (server-sig-algs, publickey-hostbound) |
| `Ssh.ServerTransport` | the server's transport: version lines, the first key exchange and every rekeying, NEWKEYS, the transport's own messages, messages held back during an exchange |
| `Ssh.UserAuthentication` | RFC 4252: `none` (the list), `publickey` (PK_OK for a query, the signature over the session id and the request), `password`; who may log in is a `TSshAccountPolicy`'s to say; ten failures end the connection |
| `Ssh.Connection` | RFC 4254 for either side: channels opened by either side (a peer's open may be answered later: `DeferOpenConfirmation`), windows and the largest packet each way, requests with and without replies, EOF on its own (`SendEofWhenFlushed`), global requests both ways (replies in order); programs derive their channels from `TSshChannel` |
| `Ssh.ClientAuthentication`, `Ssh.ClientIdentities` | the client's side of RFC 4252: `none` for the list, then each key (signed at once; as publickey-hostbound-v00 bound to the host key when the server offers it; RSA keys with rsa-sha2-512/256 from server-sig-algs), keyboard-interactive (the program answers the prompts), password |
| `Ssh.AuthorizedKeys` | authorized_keys lines and their options (`command=`, `from=`, `environment=`, `expiry-time=`, `permitopen=`, `permitlisten=`, `principals=`, `cert-authority`, `no-*`, `restrict` and what gives back) |
| `Ssh.Certificates` | OpenSSH certificates (PROTOCOL.certkeys) of ed25519, ecdsa-sha2-nistp256 and rsa keys: read, the CA's signature checked, a user certificate checked for a user and a time (principals, validity, critical options force-command and source-address, extensions as permissions) |
| `Ssh.AddressPatterns` | OpenSSH pattern lists (`*`, `?`, `!`) and address lists with IPv4 and IPv6 CIDR blocks (an IPv4 mapped address matched as IPv4) |
| `Ssh.KnownHosts` | known_hosts lookups (name lists, `[host]:port`, hashed names, `@revoked`) and new lines |
| `Ssh.AgentProtocol` | the agent protocol's messages (list keys, sign) and a reader putting a stream back into messages |
| `Ssh.PolledChannels` | how a program's one loop serves channels and listeners: each names the handles it waits on and what to do when one is ready, and is polled after every wait |
| `Ssh.HandleWriters`, `Ssh.SocketChannels`, `Ssh.AgentChannels` | (input and output) writer threads for pipes, terminals and sockets; channels joined to TCP connections (connecting without waiting) and TCP listeners for forwarding; the agent relay and the agent client over named ports |

Both sides offer `mlkem768x25519-sha256` first, then `curve25519-sha256`
and `curve25519-sha256@libssh.org`; the server offers the host key
algorithms it has keys (and certificates) for, the three ciphers and no
compression. The hybrid method stays secret against someone recording
the connection now to break it later with a quantum computer as long as
ML-KEM holds, and against everyone today as long as X25519 does; OpenSSH
9.9 and later choose it by default and OpenSSH 10 warns about a
connection without it. Every cipher is authenticated encryption, so no MAC is
chosen (as OpenSSH does for them); `hmac-sha2-256` is listed only so the
MAC lists are not empty. Two OpenSSH extensions matter to its clients:

- **ext-info** (RFC 8308): with `ext-info-c` in the client's first
  KEXINIT, SSH_MSG_EXT_INFO follows the server's first NEWKEYS with
  `server-sig-algs` = `ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256`,
  without which clients would sign with SHA-1 RSA, and
  `publickey-hostbound@openssh.com` = `0`, so that clients sign their
  publickey requests over the server's host key too
  (publickey-hostbound-v00@openssh.com; the server takes it only with
  one of its own host keys): a signature cannot be replayed to another
  server, which OpenSSH's agent restrictions build on.
- **strict key exchange** (`kex-strict-s-v00@openssh.com`, always
  offered; on when the client offers `kex-strict-c-v00@openssh.com`):
  during the first exchange only its own messages may come and the
  client's KEXINIT must be its first packet, and the sequence numbers
  start again at 0 after every NEWKEYS, sent and received. That closes
  the Terrapin attack (a man in the middle removing packets during the
  unprotected handshake by shifting sequence numbers).

The server starts a new key exchange after 1 GiB or 2^28 packets in
either direction and takes the client's whenever it comes; messages the
layers above send meanwhile wait until its NEWKEYS is out.

**sshd** runs as the `sshd` service (`/etc/services/sshd.service`, text
and graphical modes, `ready = notify`; `service stop|start|restart
sshd`). The listening process (`Sshd.Listener`) reads
`/etc/ssh/sshd_config` (`Sshd.Configuration`), makes missing host keys
(`Sshd.HostKeyStore`: the kind from the file's name, written with mode
0600 set before the key goes in, `PATH.pub` next to it; `/etc/ssh` by
default), listens on IPv4 and, when it can, IPv6, and starts itself
again as `sshd --connection -f CONFIG` for each connection, the socket
as its standard input (at most 32 at once). So each connection is a
process of its own in the service's session: one that fails takes
nothing else with it, and stopping the service ends them all.

`sshd_config` takes OpenSSH's keywords: `Port`,
`PasswordAuthentication`, `PubkeyAuthentication`,
`KbdInteractiveAuthentication` (yes), `PermitRootLogin`, `HostKey` (one
per key), `HostCertificate`, `TrustedUserCAKeys`, `AuthorizedKeysFile`
(`%h`, `%u`), `Subsystem sftp PROGRAM`, `LoginGraceTime` (seconds to log
in, 120), `MaxSessions` (session channels per connection, 8),
`AllowTcpForwarding` (yes/all, local, remote, no), `GatewayPorts` (no,
yes, clientspecified), `PermitOpen` (any, none, host:port ...),
`AllowAgentForwarding`, `PermitTTY`, `PermitUserEnvironment` (no),
`ForceCommand`, `ClientAliveInterval` (0) and `ClientAliveCountMax` (3),
`TCPKeepAlive` (TCP keep-alives on the connections, yes), and **Match**
blocks: `Match User`, `Group`, `Address` (CIDR too), `LocalPort` (all
given must match) or `All`, followed by the keywords that can differ per
connection (the authentication methods, PermitRootLogin, the forwarding
and agent settings, PermitTTY, ForceCommand, the keep-alives,
MaxSessions, TrustedUserCAKeys, AuthorizedKeysFile,
PermitUserEnvironment); for each keyword the first value that applies
wins, as in OpenSSH. Before the user is known (the method list of a
`none` request is the user's), only Address and LocalPort can match; the
connection's configuration is settled once it has logged in.
`sshd -t` checks it and the host keys.

A connection's process (`Sshd.ConnectionLoop`) waits on the socket, the
input writers' progress event and every session's output and program at
once (`WaitForHandles`), and with them whatever the channels and
forwardings wait on (`Ssh.PolledChannels`). Accounts (`Sshd.Accounts`):
an existing user whose password is not locked, whose shell is not
`/bin/false` (and root only with `PermitRootLogin yes`); a key from the
AuthorizedKeysFile, read as root, with its options - `from=` must match
the client's address, `expiry-time=` must not have passed, and the rest
go with the login (below); a user certificate whose CA is in
TrustedUserCAKeys or on an authorized_keys line with `cert-authority`
(and `principals=`), for this user, valid now, from an address its
`source-address` allows, its `force-command` and missing extensions
becoming options as authorized_keys ones would; the account's password
(`Util.Logins`), by `password` or by `keyboard-interactive` (one
`Password: ` prompt), never an empty one, a wrong one answered after a
second.

Each **session channel** (`Sshd.Sessions`) runs one program as the user
(`StartAsUserWithVariables` in `Util.Logins`, in a session of its own),
with the login environment plus `SSH_CONNECTION`, `SSH_CLIENT`, `TERM`,
`SSH_TTY` and the client's `LANG`/`LC_*`:

- `pty-req` then `shell` or `exec`: a pseudo-terminal of the size asked
  for, the program in a new foreground group with the terminal as its
  controlling terminal, as a terminal window starts its shell;
  `window-change` sets the terminal's size; `signal INT` types Ctrl-C.
  The terminal's output gets a carriage return before each bare line
  feed (`Ssh.TerminalOutput`): a pseudo-terminal passes a line feed on
  as written, for the terminal window to move to the next line's
  start, but the client's terminal (xterm, PuTTY) only moves down, as
  a Unix terminal's ONLCR would have added the return; without it every
  program's lines stepped to the right over SSH;
- without a terminal: three pipes, standard error sent as extended data;
- `subsystem sftp`: the configured `sftp-server`;
- `signal`: otherwise the program ends with 128 plus the signal number.

What the client sends goes to the program through an **input writer**
(`Sshd.InputWriters`), a thread per session: a pipe write waits until
every byte is in, and a program writing its own output (which the
connection has to keep reading) would otherwise stop the connection -
scp and sftp keep many requests in flight while replies come back. The
thread signals the connection after each write, and only then is the
channel's window opened again, so a client never has more in flight
than the program takes. The program's output is read only while less
than 64 KiB waits for the client's window. When the program ends (and,
on pipes, its output is read to the end), the channel sends EOF,
`exit-status` and CLOSE; whatever the program left running in its
session is ended, and on a terminal the master side is closed (hang-up).
Closing the channel or losing the connection ends the program too. The
log (`/var/log/sshd.log`) says who connected, logged in with what,
which key (fingerprint), what ran and how it ended; never a password.

**sftp-server** speaks SFTP version 3 (the draft OpenSSH follows) on its
standard input and output, as the user: open, close, read, write, stat,
lstat, fstat, setstat, fsetstat, opendir, readdir (with `ls -l` lines),
mkdir, rmdir, remove, rename (not over an existing file), realpath,
readlink and symlink (OpenSSH's argument order), and the extensions
`posix-rename@openssh.com`, `expand-path@openssh.com` (scp's `~/` paths),
`fsync@openssh.com` and `limits@openssh.com` (64 KiB reads and writes).
Since OpenSSH 9, `scp` uses SFTP; the old scp protocol (a remote `scp`
program) is not there.

**More of the server.** A key's options and the configuration act on
the session (`Sshd.Sessions`): a forced command - the key's `command=`,
a certificate's force-command, then ForceCommand - runs as `SHELL -c`
in place of the shell, command or subsystem asked for, which goes in
`SSH_ORIGINAL_COMMAND`; `no-pty` (or a certificate without permit-pty,
or PermitTTY no) refuses pty-req; `environment=` lines are set with
PermitUserEnvironment yes.

- **Forwarding** (`Sshd.Forwarding`): a `direct-tcpip` channel (ssh -L)
  is allowed by AllowTcpForwarding yes/all/local, PermitOpen and the
  key's `permitopen=`, refused by `no-port-forwarding`; the server
  connects without waiting and confirms the channel when the connection
  is made (a refused connection refuses the channel), the loop looking
  at connecting sockets every 20 ms. `tcpip-forward` (ssh -R) is allowed
  by AllowTcpForwarding yes/all/remote and `permitlisten=`; GatewayPorts
  no listens on the loopback address only, yes on every address,
  clientspecified where the client says; ports below 1024 only for
  root; port 0 takes any and the reply names it. Each connection to it
  opens a `forwarded-tcpip` channel to the client; `cancel-tcpip-forward`
  stops it. A forwarded socket's channel (`Ssh.SocketChannels`) writes
  what it receives through a writer thread (the window opening as the
  socket takes it) and reads the socket only while less than 64 KiB
  waits for the peer's window; end of file goes each way on its own (the
  socket shut down for sending, EOF on the channel) and the channel
  closes once both are done or the socket breaks.
- **Agent forwarding** (`Sshd.AgentForwarding`, `Ssh.AgentChannels`):
  OpenSSH makes a Unix domain socket for `auth-agent-req@openssh.com`;
  the system has none, and the nearest local IPC is a named port
  (`Processes.Channels`), which also tells who connected. A session that
  asks (AllowAgentForwarding, no `no-agent-forwarding`) gets a port
  `sshagent-PROCESS-N` and `SSH_AUTH_SOCK=port:sshagent-PROCESS-N`; a
  connection to it from the session's user (or root; others are turned
  away by `GetChannelPeer`) opens an `auth-agent@openssh.com` channel to
  the client, and the agent protocol's bytes pass unchanged: local
  messages (up to 16 KiB) one way, channel data the other. The system's
  `ssh` and `ssh-add` connect to such an `SSH_AUTH_SOCK`.
- **Host certificates**: each HostCertificate (a line as `ssh-keygen -s
  -h` writes it) for one of the host keys is offered as its own host key
  algorithm (`ssh-ed25519-cert-v01@openssh.com`, ...), first; the
  certificate goes as K_S and the key signs.
- **Keep-alives**: with ClientAliveInterval, a client silent that long
  gets a `keepalive@openssh.com` global request (any reply, even a
  refusal, answers it); after ClientAliveCountMax unanswered ones the
  connection ends ("Timeout, client not responding"). TCPKeepAlive sets
  the socket option (`SocketOptionKeepAlive`) on the listening sockets.

**The client.** `ssh` (`SshClient.*` in `userland/commands/ssh`) parses OpenSSH's
command line (options stop at the destination; `-o` takes the usual
ssh_config names; no ssh_config file is read), connects, and runs one
loop like the server's over the socket, standard input, the -L
listeners and the forwarded sockets:

- the host key is checked against `~/.ssh/known_hosts`
  (`SshClient.HostKeyCheck`, StrictHostKeyChecking ask/accept-new/no/yes;
  a changed or revoked key is always refused, with OpenSSH's warning);
- identities: the agent's keys (SSH_AUTH_SOCK), then `-i` files or
  `~/.ssh/id_ed25519` and `~/.ssh/id_ecdsa` (unencrypted OpenSSH key
  files), then keyboard-interactive and the password, asked on the
  terminal (standard input if it is one, else `/dev/tty`; never with
  BatchMode);
- a session channel unless -N: pty-req when -t is given or the session
  is interactive on a terminal (the local terminal then in raw mode,
  Enter read as the carriage return it is, as OpenSSH's cfmakeraw
  leaves it, so a full-screen program on the server tells it from
  Ctrl+J; its size sent again when it changes), `auth-agent-req` with -A, LANG,
  then exec or shell; standard input to the channel, data to standard
  output, extended data to standard error, the exit status as ssh's own
  (255 for an error). On a terminal `~.` at the start of a line
  disconnects, `~?` lists the escapes, `~~` sends a `~`;
- -L listens (on the loopback address unless a bind address is given)
  and opens a direct-tcpip channel per connection; -R asks
  tcpip-forward and connects each forwarded-tcpip channel to its local
  target; with -A, agent channels go to the local agent.

`ssh-keygen` makes ed25519 and ecdsa key pairs in OpenSSH's format
(mode 0600, `.pub` next to it; no passphrase: `-N` must be empty), and
prints fingerprints (`-l`) and public keys (`-y`); `ssh-add -l`/`-L`
lists an agent's keys. Not there yet: sntrup761x25519-sha512, scp in the
system, encrypted key files, ssh_config files, a local agent.

**libcryptography** gained what the host keys need: Ed25519 (RFC 8032,
`Crypto.Ed25519`; extended coordinates, a ladder that swaps by masks,
reduction mod L by folding bytes) on the field arithmetic now shared
with X25519 (`Crypto.Curve25519Field`); ECDSA signing (`SignEcdsa`,
`EcdsaPublicKey` in `Crypto.Ecdsa`) with k made by RFC 6979 from the key
and the digest, so no random numbers are needed (the P-256 arithmetic
takes time that depends on k); and `Crypto.KeyGeneration` for new
Ed25519 seeds and ECDSA keys.

The post-quantum exchange uses the ML-KEM-768 that came with TLS's
X25519MLKEM768 (`Crypto.MlKem`, `Crypto.MlKemRandom`, on `Crypto.Sha3`).
ECDSA signing on P-256 and making a P-256
public key are now constant time (`Crypto.P256`): 8 fixed 32-bit limbs
mod p and mod n in Montgomery form, subtractions kept or dropped by
masks, inverses by Fermat (a public exponent), projective points added
with the complete formulas of Renes, Costello and Batina (a = -3, so the
point at infinity and doubling need no case), and k G by a Montgomery
ladder swapping by masks; P-384 still uses the variable time code.

**Tests.** The crypto host test checks Ed25519 against RFC 8032's
vectors (and refuses changed signatures and S + L) and ECDSA signing
against RFC 6979 A.2.5 and A.2.6. `make ssh-test` (`tools/SshTest`)
checks libssh on the host: RFC 4251's mpint examples, base64, the
packet layer of every cipher (sizes from 1 to 40000 bytes, a byte at a
time, the padding rules, changed packets and bad lengths refused), a
chacha20-poly1305 and two AES-GCM packets, the curve25519-sha256 hash
and derived keys, host key signatures, OpenSSH key files, RSA
signatures and authorized_keys lines against answers
`make-vectors.py` works out with Python and OpenSSL when the test is
built; and the server's layers against a small client in memory (the
host key's signature over H, strict kex, EXT_INFO, passwords, publickey
with PK_OK and the signed request, a channel with a request, data, a
rekeying and its orderly end, a stray packet before KEXINIT refused).
`scripts/test-ssh.py` (the last part of `make test`) boots the system
with QEMU forwarding a free port to port 22 and uses the host's
OpenSSH: exec with each cipher, host key and client key kind (ed25519,
ecdsa, rsa-sha2-512), 300 KB through `cat`, `ssh -tt` (tty, `stty
size`, the exit status), two channels over one connection
(ControlMaster), `scp` both ways, an `sftp` batch, password logins for
the user and root, and a wrong key, a wrong password and a locked
account refused. Then the additions: mlkem768x25519-sha256 as the
default (`ssh -v` names it; OpenSSH's post-quantum warning is gone) and
forced, `-L` and `-R` to an echo server on the host, agent forwarding
with the host's ssh-agent (`ssh-add -l` in the guest, and the guest's
own `ssh` logging in to its sshd over loopback with the forwarded key),
the guest's `ssh-keygen` and `ssh` (a new key, exec with its exit
status, a pseudo-terminal), a `command=` key, keyboard-interactive, and
after a restart with a new sshd_config a user certificate
(TrustedUserCAKeys), a host certificate checked against
`@cert-authority`, an idle session kept by keep-alives, and a
`Match User root` block. The SSH host test also checks the
mlkem768x25519 exchange (its K, H and keys against Python and OpenSSL),
the authorized_keys parser, certificates made by `ssh-keygen -s` (all
three key kinds, a bare and an expired one, a host certificate, a
publickey signature by a certificate's key), address and pattern lists,
known_hosts (hashed names, `@revoked`), Match blocks, the agent framing,
and libssh's client against its server in memory with each method and
cipher (hostbound publickey, keyboard-interactive, password, a refused
login, a session, global requests, a rekeying the client starts). The
crypto test checks the constant time P-256 against RFC 6979's
signatures and the public keys.

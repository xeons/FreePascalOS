#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""
Git test: the git, curl and openssl ports (ports/devel/git,
ports/net/curl, ports/security/openssl) in the guest. The system boots
in text mode with root on the serial console (KVM); the build machine
serves, over QEMU's user network (10.0.2.2), a repository made with its
own git:

  - smart HTTP (git http-backend behind a small CGI server of this
    script's), plain and over TLS with a certificate from a test CA made
    here with the build machine's openssl (its CA file on a second
    disk), and the same repository as files for dumb HTTP;
  - git:// (git daemon, with receive-pack).

In the guest:

  - git --version, openssl and curl (curl-config's CA bundle is the
    system's, a page over http and https, an unknown CA refused), the
    packages' own test lines (pkg test) and pkg verify;
  - a repository: init, add, commit, status, diff, log, branch, switch,
    a fast-forward and a real merge, a conflict resolved, rebase, stash
    push/list/pop, tag, show, reset, revert, grep, blame, fsck, gc;
  - git's shell parts, run through the kernel's "#!" scripts and the
    system shell: curl-config, a pre-commit hook, submodules (a shell
    script sourcing git-sh-setup), a "!" alias;
  - clones of it by plain path and file://, a push to a local bare
    repository, fetch and pull;
  - clone, fetch, push and pull over http://, https:// (the test CA
    given; refused without it), dumb http:// and git://, the pushes
    checked on the build machine;
  - ssh: a key made with the system's ssh-keygen, root's
    authorized_keys, then git over the system's ssh to the guest's own
    sshd: an scp-like address and ssh://host:port/path, clone and push;
  - nano (ports/editors/nano), git's default editor, typed into over
    the serial line: git commit without -m opens nano on the console
    (TERM=console), a message is typed, written out (Ctrl+O, Enter)
    and nano left (Ctrl+X), and the commit has that message; a file
    edited with search (Ctrl+W), cut and paste (Ctrl+K, Ctrl+U), an
    arrow key and undo (Alt+U); and git commit in nano over the
    system's ssh with a pseudo-terminal (ssh -t), whose size changes
    while nano runs (stty rows 20 cols 60 from the session): nano
    takes SIGWINCH and draws itself again at the new size.

    test-git.py <esp-directory> <system-disk-image>

GIT_TEST_SHELL runs commands (separated by ";;") first and prints what
they print. Prints "GIT TEST PASSED" and exits with 0 when every check
passed (and when the system disk has no git: the ports need the C
toolchain).
"""
import http.server
import os
import re
import shutil
import socket
import socketserver
import ssl
import subprocess
import sys
import threading
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
work = os.path.abspath(os.path.join(build_directory, 'git-test'))
image_root = os.path.join(build_directory, 'ports', 'image-root')
if not os.path.exists(os.path.join(image_root, 'usr', 'local', 'bin', 'git')):
    print('GIT TEST PASSED: skipped, the system disk has no git (the ports need the C toolchain)')
    sys.exit(0)

shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))


def host(*command, cwd=None, environment=None):
    merged = dict(os.environ, GIT_CONFIG_NOSYSTEM='1', HOME=work, GIT_AUTHOR_NAME='Build Machine',
                  GIT_AUTHOR_EMAIL='build@example.com', GIT_COMMITTER_NAME='Build Machine',
                  GIT_COMMITTER_EMAIL='build@example.com')
    merged.update(environment or {})
    return subprocess.run(list(command), cwd=cwd, env=merged, check=True, capture_output=True,
                          text=True).stdout


# The repositories the build machine serves: served.git (smart HTTP,
# HTTPS and git://, pushes allowed) and a copy of it as plain files for
# dumb HTTP.
repositories = os.path.join(work, 'repositories')
source = os.path.join(work, 'source')
os.makedirs(repositories)
host('git', 'init', '-q', '-b', 'main', source)
for number in range(1, 4):
    with open(os.path.join(source, 'file%d.txt' % number), 'w') as file:
        file.write('served file %d\n' % number + 'x' * 5000 * number + '\n')
    host('git', 'add', '.', cwd=source)
    host('git', 'commit', '-q', '-m', 'served commit %d' % number, cwd=source)
host('git', 'tag', 'v1.0', cwd=source)
served = os.path.join(repositories, 'served.git')
host('git', 'clone', '-q', '--bare', source, served)
host('git', 'config', 'http.receivepack', 'true', cwd=served)
host('git', 'config', 'daemon.receivepack', 'true', cwd=served)
served_head = host('git', 'rev-parse', 'HEAD', cwd=served).strip()
files_root = os.path.join(work, 'files')
os.makedirs(os.path.join(files_root, 'dumb'))
shutil.copytree(served, os.path.join(files_root, 'dumb', 'dumb.git'))
host('git', 'update-server-info', cwd=os.path.join(files_root, 'dumb', 'dumb.git'))
with open(os.path.join(files_root, 'hello.txt'), 'w') as page:
    page.write('git-test-page\n')

# A CA and a certificate for 10.0.2.2 (the build machine as the guest
# sees it).
certificates = os.path.join(work, 'certificates')
os.makedirs(certificates)
with open(os.path.join(certificates, 'server.ext'), 'w') as extensions:
    extensions.write('subjectAltName=IP:10.0.2.2\nextendedKeyUsage=serverAuth\n'
                     'basicConstraints=critical,CA:FALSE\n')
host('openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes',
     '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '30', '-subj', '/CN=FreePascalOS git test CA',
     '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign,cRLSign',
     cwd=certificates)
host('openssl', 'req', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes',
     '-keyout', 'server.key', '-out', 'server.csr', '-subj', '/CN=10.0.2.2', cwd=certificates)
host('openssl', 'x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial',
     '-out', 'server.pem', '-days', '30', '-extfile', 'server.ext', cwd=certificates)

# The second disk: the CA's certificate.
content = os.path.join(work, 'content')
os.makedirs(content)
shutil.copy(os.path.join(certificates, 'ca.pem'), os.path.join(content, 'git-test-ca.pem'))
test_disk = os.path.join(work, 'gittest.img')
subprocess.run(['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'GITTEST', '-d', content, '-E', 'root_owner=0:0',
                test_disk, '16M'], check=True)


class GitHandler(http.server.SimpleHTTPRequestHandler):
    """Files from files_root; /git/... through git http-backend (CGI)."""

    def __init__(self, *arguments, **keywords):
        super().__init__(*arguments, directory=files_root, **keywords)

    def log_message(self, *arguments):
        pass

    def read_body(self):
        if self.headers.get('Transfer-Encoding', '').lower() == 'chunked':
            body = bytearray()
            while True:
                size = int(self.rfile.readline().split(b';')[0].strip(), 16)
                if size == 0:
                    while self.rfile.readline() not in (b'\r\n', b'\n', b''):
                        pass
                    return bytes(body)
                body.extend(self.rfile.read(size))
                self.rfile.readline()
        return self.rfile.read(int(self.headers.get('Content-Length', '0')))

    def backend(self):
        path, _, query = self.path.partition('?')
        body = self.read_body() if self.command == 'POST' else b''
        environment = dict(os.environ, GIT_PROJECT_ROOT=repositories, GIT_HTTP_EXPORT_ALL='1',
                           REQUEST_METHOD=self.command, PATH_INFO=path[len('/git'):], QUERY_STRING=query,
                           REMOTE_USER='tester', REMOTE_ADDR=self.client_address[0],
                           CONTENT_TYPE=self.headers.get('Content-Type', ''),
                           CONTENT_LENGTH=str(len(body)), GIT_CONFIG_NOSYSTEM='1', HOME=work)
        for header, variable in (('Git-Protocol', 'GIT_PROTOCOL'),
                                 ('Content-Encoding', 'HTTP_CONTENT_ENCODING')):
            if self.headers.get(header):
                environment[variable] = self.headers[header]
        result = subprocess.run(['git', 'http-backend'], input=body, capture_output=True, env=environment)
        head, _, payload = result.stdout.partition(b'\r\n\r\n')
        if not _:
            head, _, payload = result.stdout.partition(b'\n\n')
        status = 200
        headers = []
        for line in head.decode('latin-1').splitlines():
            name, _, value = line.partition(':')
            if name.lower() == 'status':
                status = int(value.split()[0])
            elif name:
                headers.append((name, value.strip()))
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path.startswith('/git/'):
            self.backend()
        else:
            super().do_GET()

    def do_POST(self):
        self.backend()


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


http_server = Server(('127.0.0.1', 0), GitHandler)
http_port = http_server.server_address[1]
threading.Thread(target=http_server.serve_forever, daemon=True).start()
https_server = Server(('127.0.0.1', 0), GitHandler)
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(os.path.join(certificates, 'server.pem'), os.path.join(certificates, 'server.key'))
https_server.socket = tls.wrap_socket(https_server.socket, server_side=True)
https_port = https_server.server_address[1]
threading.Thread(target=https_server.serve_forever, daemon=True).start()
with socket.socket() as probe:
    probe.bind(('127.0.0.1', 0))
    daemon_port = probe.getsockname()[1]
daemon = subprocess.Popen(['git', 'daemon', '--reuseaddr', '--listen=127.0.0.1', '--port=%d' % daemon_port,
                           '--base-path=' + repositories, '--export-all', '--enable=receive-pack',
                           repositories],
                          stdout=subprocess.DEVNULL, stderr=open(os.path.join(work, 'git-daemon.log'), 'wb'),
                          env=dict(os.environ, GIT_CONFIG_NOSYSTEM='1', HOME=work))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

serial_log = os.path.join(work, 'serial.log')
for suffix in ('.in', '.out'):
    os.mkfifo(os.path.join(work, 'serial' + suffix))

accelerated = os.environ.get('ACCEL', 'kvm') == 'kvm' and os.path.exists('/dev/kvm')
qemu = subprocess.Popen([
    'qemu-system-x86_64', '-machine', 'q35',
    *(['-accel', 'kvm', '-cpu', 'host'] if accelerated else ['-cpu', 'max']),
    '-m', '2G', '-smp', '4',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-drive', 'if=none,id=gittest,format=raw,cache=unsafe,file=' + test_disk,
    '-device', 'virtio-blk-pci,drive=gittest',
    '-netdev', 'user,id=net0', '-device', 'virtio-net-pci,netdev=net0',
    '-serial', 'pipe:' + os.path.join(work, 'serial'),
    '-display', 'none'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    stderr=open(os.path.join(work, 'qemu-errors.log'), 'wb'))

serial_out = os.open(os.path.join(work, 'serial.out'), os.O_RDONLY | os.O_NONBLOCK)
received = bytearray()


def save_log():
    with open(serial_log, 'wb') as log:
        log.write(received)


def stop_servers():
    http_server.shutdown()
    https_server.shutdown()
    daemon.kill()


def give_up(message):
    save_log()
    print('GIT TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
    qemu.kill()
    stop_servers()
    sys.exit(1)


def open_serial_input():
    deadline = time.time() + 60
    while time.time() < deadline:
        if qemu.poll() is not None:
            break
        try:
            descriptor = os.open(os.path.join(work, 'serial.in'), os.O_WRONLY | os.O_NONBLOCK)
            os.set_blocking(descriptor, True)
            return os.fdopen(descriptor, 'wb', buffering=0)
        except OSError:
            time.sleep(0.1)
    give_up('QEMU did not start (errors in ' + os.path.join(work, 'qemu-errors.log') + ')')


serial_in = open_serial_input()


def collect(seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            chunk = os.read(serial_out, 4096)
            if chunk:
                received.extend(chunk)
                continue
        except BlockingIOError:
            pass
        time.sleep(0.05)


def wait_for(text, seconds, start=0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        collect(0.2)
        if text.encode() in received[start:]:
            return True
        if qemu.poll() is not None:
            return False
    return False


def type_on_serial(data):
    try:
        for byte in data:
            serial_in.write(bytes([byte]))
            time.sleep(0.003)
    except BrokenPipeError:
        give_up('QEMU ended during the test')


marker_number = 0


def shell(command, seconds=120):
    """Runs command on the serial shell; what it printed."""
    global marker_number
    marker_number += 1
    marker = 'STEP%d' % marker_number
    start = len(received)
    type_on_serial(command.encode() + b'; m=DONE; echo ' + marker.encode() + b' $m\r')
    finished = wait_for(marker + ' DONE', seconds, start)
    output = bytes(received[start:]).decode(errors='replace').replace('\r', '')
    if not finished:
        output += '\n(no end after %d seconds)' % seconds
    return output


results = []


def check(name, condition, detail=''):
    results.append((name, bool(condition)))
    print(('ok   ' if condition else 'FAIL ') + name)
    if not condition and detail:
        print('  ' + detail.strip()[-3000:].replace('\n', '\n  '))
    sys.stdout.flush()


def editor_step(name, command, actions, expected=None, seconds=180):
    """command run in the guest while keys are typed into it (a
    full-screen program on the serial line): actions are (keys, text)
    pairs carried out in turn - the keys typed, then the text waited
    for in what came after them (None: a pause). Passes when every text
    came, the command ended with status 0 and every expected text
    appears in what it printed after the program. Returns the output
    from the start."""
    global marker_number
    marker_number += 1
    marker = 'STEP%d' % marker_number
    tag = 'OK-' + name.replace(' ', '-')
    start = len(received)
    type_on_serial(('( ' + command + ' ) && echo ' + tag + '; m=DONE; echo ' + marker + ' $m\r').encode())
    missing = []
    for keys, text in actions:
        position = len(received)
        if keys:
            type_on_serial(keys)
        if text is None:
            collect(1.0)
        elif wait_for(text, 60, position):
            collect(0.5)
        else:
            missing.append(text)
            break
    finished = wait_for(marker + ' DONE', seconds, start)
    output = bytes(received[start:]).decode(errors='replace').replace('\r', '')
    if not finished:
        output += '\n(no end after %d seconds)' % seconds
    after = output.split('echo ' + tag, 1)[-1]
    passed = not missing and tag in after
    for text in expected or []:
        passed = passed and text in after
    detail = output[-3000:]
    if missing:
        detail = 'never came: %r\n' % missing[0] + detail
    check(name, passed, detail)
    return output


def step(name, command, expected=None, seconds=180):
    """command run in the guest; passes when it ends with status 0 (and
    every expected text appears)."""
    output = shell('( ' + command + ' ) && echo OK-"' + name.replace(' ', '-') + '"', seconds)
    passed = ('OK-' + name.replace(' ', '-')) in output.split('echo OK-', 1)[-1]
    for text in expected or []:
        passed = passed and text in output
    check(name, passed, output)
    return output


if not wait_for('fpos:/$ ', 180):
    give_up('the shell did not start')

volume = ''
listing = ''
deadline = time.time() + 60
while not volume and time.time() < deadline:
    listing = shell('for d in /volumes/* /disk*; do if test -e $d/git-test-ca.pem; then echo DISK-AT=$d; fi; done',
                    30)
    for match in re.finditer(r'DISK-AT=(/\S+)', listing):
        if '$' not in match.group(1):
            volume = match.group(1)
            break
    if not volume:
        time.sleep(1)
if not volume:
    give_up('the test disk is not mounted: ' + listing)
ca_file = volume + '/git-test-ca.pem'

for command in [c for c in os.environ.get('GIT_TEST_SHELL', '').split(';;') if c]:
    print('$ ' + command + '\n' + shell(command, 300))

http_base = 'http://10.0.2.2:%d' % http_port
https_base = 'https://10.0.2.2:%d' % https_port
git_base = 'git://10.0.2.2:%d' % daemon_port

# The network comes up while the shell starts (DHCP): the first steps
# that need it wait for the build machine's server first.
shell('for i in $(seq 60); do curl -s -o /dev/null ' + http_base + '/hello.txt && break; sleep 1; done', 90)

# The tools.
step('git --version', 'git --version', ['git version 2.56.1'])
step('openssl version', 'openssl version && echo -n abc | openssl dgst -sha256',
     ['OpenSSL 3.5.10', 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'])
step('curl uses the system CA bundle', 'curl-config --ca', ['/etc/ssl/certs/ca-certificates.crt'])
step('curl over http', 'curl -sS ' + http_base + '/hello.txt', ['git-test-page'])
step('curl over https with the test CA', 'curl -sS --cacert ' + ca_file + ' ' + https_base + '/hello.txt',
     ['git-test-page'])
step('pkg test and verify', 'pkg test openssl curl git && pkg verify openssl curl git')
step('curl refuses an unknown CA',
     'curl -sS ' + https_base + '/hello.txt; test $? = 60', ['certificate'])

# Settings for every command after.
shell('export HOME=/tmp/githome GIT_PAGER=cat; rm -rf /tmp/githome /tmp/gt; mkdir -p /tmp/githome /tmp/gt')
step('git config', 'git config --global user.name "Guest User" && git config --global user.email guest@example.com'
     ' && git config --global init.defaultBranch main && git config --global color.ui false && '
     'git config --global user.name', ['Guest User'])

# One repository, locally.
step('init, add, commit',
     'cd /tmp/gt && git init -q repo && cd repo && printf "one\\ntwo\\nthree\\n" > a.txt && '
     'echo first > b.txt && git add a.txt b.txt && git commit -q -m "first commit" && git log --oneline',
     ['first commit'])
step('status and diff',
     'cd /tmp/gt/repo && echo changed >> b.txt && echo new > c.txt && git status --short && git diff',
     [' M b.txt', '?? c.txt', '+changed'])
step('commit -a, log, show',
     'cd /tmp/gt/repo && git add c.txt && git commit -q -a -m "second commit" && git log --format="%s by %an" '
     '&& git show --stat HEAD',
     ['second commit by Guest User', 'first commit by Guest User', 'c.txt'])
step('branch and switch',
     'cd /tmp/gt/repo && git branch topic && git switch -q topic && echo topic > d.txt && git add d.txt && '
     'git commit -q -m "topic commit" && git branch --list && git switch -q main && test ! -e d.txt',
     ['* topic', 'main'])
step('fast-forward merge',
     'cd /tmp/gt/repo && git merge --ff-only topic && test -e d.txt && git log --oneline -1', ['topic commit'])
step('merge of two lines of work',
     'cd /tmp/gt/repo && git switch -q -c side && echo side > e.txt && git add e.txt && git commit -q -m side && '
     'git switch -q main && echo mainline > f.txt && git add f.txt && git commit -q -m mainline && '
     'git merge -q --no-edit side && git log --oneline --graph -4 && test -e e.txt && test -e f.txt',
     ["Merge branch 'side'"])
step('a conflict, resolved',
     'cd /tmp/gt/repo && git switch -q -c other && sed "s/two/two from other/" a.txt > t && mv t a.txt && '
     'git commit -q -a -m "other edit" && git switch -q main && sed "s/two/two from main/" a.txt > t && '
     'mv t a.txt && git commit -q -a -m "main edit"; git merge other; git status --short; '
     'grep -c "^<<<<<<<" a.txt; printf "one\\ntwo from both\\nthree\\n" > a.txt && git add a.txt && '
     'git commit -q --no-edit && git log -1 --format=%s && git status --short | wc -l',
     ['CONFLICT (content): Merge conflict in a.txt', 'UU a.txt', "Merge branch 'other'"])
step('rebase',
     'cd /tmp/gt/repo && git switch -q -c feature HEAD~3 && echo feature > g.txt && git add g.txt && '
     'git commit -q -m "feature commit" && git rebase main && git log --format=%s -2 && '
     'git merge-base --is-ancestor main feature',
     ['feature commit', 'Successfully rebased'])
step('stash push, list and pop',
     'cd /tmp/gt/repo && git switch -q main && echo stashed >> b.txt && git stash push -q -m "work in progress" '
     '&& git status --short | wc -l && git stash list && git stash pop -q && grep stashed b.txt && '
     'git checkout -- b.txt',
     ['stash@{0}: On main: work in progress', 'stashed'])
step('tag, describe, reset and revert',
     'cd /tmp/gt/repo && git tag -a v1 -m "version one" && git describe && echo bad > h.txt && git add h.txt && '
     'git commit -q -m bad && git revert --no-edit HEAD && test ! -e h.txt && git reset -q --hard v1 && '
     'git log -1 --format=%s && git describe',
     ['v1'])
step('grep, blame and log -p',
     'cd /tmp/gt/repo && git grep -n "two from" && git blame -s a.txt | head -n 2 && git log -p -1 a.txt | head',
     ['a.txt:2:two from both'])
step('fsck and gc', 'cd /tmp/gt/repo && git fsck --no-dangling && git gc -q && git count-objects -v', ['count: 0'])

# nano, git's default editor, on the console (the serial line,
# TERM=console). Enter comes as the carriage return a terminal sends
# (nano reads Ctrl+J as Justify).
CTRL_O, CTRL_X, CTRL_W, CTRL_K, CTRL_U = b'\x0f', b'\x18', b'\x17', b'\x0b', b'\x15'
step('nano is git\'s editor', 'env -u GIT_EDITOR -u VISUAL -u EDITOR git var GIT_EDITOR && nano --version | head -n 1 '
     '&& pkg test ncurses nano', ['GNU nano, version 9.4'])
editor_step('git commit in nano on the console',
            'cd /tmp/gt/repo && echo nano-edit >> b.txt && env -u GIT_EDITOR -u VISUAL -u EDITOR git commit -q -a && '
            'git log -1 --format=%s:%b',
            [(None, 'GNU nano 9.4'), (b'Commit typed in nano', None),
             (CTRL_O, 'Write to File'), (b'\r', 'Wrote'), (CTRL_X, None)],
            ['Commit typed in nano:'])
editor_step('nano: search, cut, paste, undo',
            'rm -f /tmp/gt/n.txt && nano /tmp/gt/n.txt && tr "\\n" , < /tmp/gt/n.txt && echo',
            [(None, 'GNU nano 9.4'), (b'one\rtwo\rthree', None),
             (CTRL_W, 'Search'), (b'two\r', None), (CTRL_K, None), (b'\x1b[B', None), (CTRL_U, None),
             (b'X', None), (b'\x1bu', None),
             (CTRL_O, 'Write to File'), (b'\r', 'Wrote 3 lines'), (CTRL_X, None)],
            ['one,three,two,'])

# Clones and remotes on this machine.
step('clone by path', 'cd /tmp/gt && git clone -q repo by-path && cd by-path && git log --oneline | wc -l '
     '&& git remote -v', ['origin\t/tmp/gt/repo'])
step('clone by file://', 'cd /tmp/gt && git clone -q file:///tmp/gt/repo by-url && cd by-url && '
     'git rev-parse HEAD > ../h1 && cd ../repo && git rev-parse HEAD > ../h2 && diff ../h1 ../h2')
step('push to a local bare repository',
     'cd /tmp/gt && git init -q --bare bare.git && cd by-path && git push -q /tmp/gt/bare.git main && '
     'git --git-dir=/tmp/gt/bare.git log --oneline -1')
step('fetch and pull',
     'cd /tmp/gt/repo && echo later > i.txt && git add i.txt && git commit -q -m "later commit" && '
     'cd ../by-path && git fetch -q && git log --oneline origin/main -1 && git pull -q --ff-only && '
     'test -e i.txt', ['later commit'])

# git's shell scripts and hooks: "#!" scripts run by the kernel.
step('curl-config (a shell script)', 'curl-config --version', ['libcurl 8.24.0'])
step('a pre-commit hook',
     'cd /tmp/gt/repo && printf "#!/bin/sh\\necho hook-ran-\\$(git rev-parse --abbrev-ref HEAD)\\n" > '
     '.git/hooks/pre-commit && chmod +x .git/hooks/pre-commit && echo hooked > j.txt && git add j.txt && '
     'git commit -q -m hooked', ['hook-ran-main'])
step('submodules (git-submodule is a shell script)',
     'cd /tmp/gt/repo && git -c protocol.file.allow=always submodule add -q /tmp/gt/bare.git sub && '
     'git commit -q -m "a submodule" && git submodule status && cd /tmp/gt && '
     'git -c protocol.file.allow=always clone -q --recurse-submodules repo with-sub && test -e with-sub/sub/a.txt',
     [' sub ('])
step('an alias running the shell', 'cd /tmp/gt/repo && git config alias.hello "!echo alias-ran-in \\$(pwd)" && '
     'git hello', ['alias-ran-in /tmp/gt/repo'])

# Over the network, from and to the build machine.
step('clone over http (smart)', 'cd /tmp/gt && git clone -q ' + http_base + '/git/served.git http-clone && '
     'cd http-clone && git log --format=%s && git describe --tags', ['served commit 3', 'v1.0'], 300)
step('push over http',
     'cd /tmp/gt/http-clone && echo pushed-http > http.txt && git add http.txt && '
     'git commit -q -m "pushed over http" && git push -q origin main', None, 300)
check('the http push reached the build machine',
      'pushed over http' in host('git', 'log', '-1', '--format=%s', cwd=served))
step('clone over https (smart, the test CA)',
     'cd /tmp/gt && GIT_SSL_CAINFO=' + ca_file + ' git clone -q ' + https_base + '/git/served.git https-clone && '
     'cd https-clone && git log -1 --format=%s', ['pushed over http'], 300)
step('https refused without the CA',
     'cd /tmp/gt && git clone -q ' + https_base + '/git/served.git refused; test $? = 128 && test ! -e refused',
     ['SSL certificate problem'], 300)
step('push and fetch over https',
     'cd /tmp/gt/https-clone && git config http.sslCAInfo ' + ca_file + ' && echo pushed-https > https.txt && '
     'git add https.txt && git commit -q -m "pushed over https" && git push -q origin main && '
     'cd ../http-clone && git pull -q --ff-only && git log -1 --format=%s', ['pushed over https'], 300)
check('the https push reached the build machine',
      'pushed over https' in host('git', 'log', '-1', '--format=%s', cwd=served))
step('clone over dumb http', 'cd /tmp/gt && git clone -q ' + http_base + '/dumb/dumb.git dumb-clone && '
     'cd dumb-clone && git rev-parse HEAD', [served_head], 300)
step('clone and push over git://',
     'cd /tmp/gt && git clone -q ' + git_base + '/served.git daemon-clone && cd daemon-clone && '
     'echo pushed-daemon > daemon.txt && git add daemon.txt && git commit -q -m "pushed over git" && '
     'git push -q origin main', None, 300)
check('the git:// push reached the build machine',
      'pushed over git' in host('git', 'log', '-1', '--format=%s', cwd=served))

# ssh: the system's client to the guest's own sshd, as root.
step('ssh key for git',
     'mkdir -p /.ssh && rm -f /.ssh/id_ed25519 /.ssh/id_ed25519.pub && '
     'ssh-keygen -q -t ed25519 -N "" -f /.ssh/id_ed25519 && cat /.ssh/id_ed25519.pub >> /.ssh/authorized_keys && '
     'HOME=/ ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@127.0.0.1 echo ssh-ready',
     ['ssh-ready'], 120)
step('clone over ssh (scp-like address)',
     'cd /tmp/gt && cp /tmp/githome/.gitconfig /.gitconfig && HOME=/ git clone -q root@127.0.0.1:/tmp/gt/bare.git '
     'ssh-clone && cd ssh-clone && git rev-parse HEAD > ../s1 && git --git-dir=/tmp/gt/bare.git rev-parse main > '
     '../s2 && diff ../s1 ../s2', None, 300)
step('push over ssh',
     'cd /tmp/gt/ssh-clone && echo pushed-ssh > ssh.txt && git add ssh.txt && git commit -q -m "pushed over ssh" '
     '&& HOME=/ git push -q origin main && git --git-dir=/tmp/gt/bare.git log -1 --format=%s',
     ['pushed over ssh'], 300)
step('clone and fetch over ssh:// with a port',
     'cd /tmp/gt && HOME=/ git clone -q ssh://root@127.0.0.1:22/tmp/gt/bare.git ssh-url && cd ssh-url && '
     'HOME=/ git fetch -q && git log -1 --format=%s', ['pushed over ssh'], 300)

# nano over ssh with a pseudo-terminal: the session's terminal is made
# 20 by 60 once nano runs (a script in the background: stty on the
# session's terminal, /dev/tty), so nano, the foreground, gets SIGWINCH
# and draws its screen again (clear) within 20 rows and 60 columns. (The
# shell runs a compound command ending in '&' itself, to its end, so the
# background job is a program: sh with a script.)
shell("printf 'while true; do pgrep nano > /dev/null && break; sleep 1; done\\nsleep 3\\n"
      "stty rows 20 cols 60 < /dev/tty\\n' > /tmp/gt/resize.sh")
output = editor_step('git commit in nano over ssh, resized',
                     'cd /tmp/gt/repo && HOME=/ ssh -t -o BatchMode=yes root@127.0.0.1 '
                     '"cd /tmp/gt/repo; echo ssh-edit >> b.txt; sh /tmp/gt/resize.sh & '
                     'env -u GIT_EDITOR -u VISUAL -u EDITOR git commit -q -a" && git log -1 --format=%s:%b',
                     [(None, 'GNU nano 9.4'), (b'', '\x1b[2J'),
                      (b'Commit typed over ssh', None), (CTRL_O, 'Write to File'), (b'\r', 'Wrote'),
                      (CTRL_X, None)],
                     ['Commit typed over ssh:'], 300)
redrawn = output.split('\x1b[2J')
after_resize = redrawn[-1] if len(redrawn) > 2 else ''
places = [(int(row), int(column)) for row, column in re.findall(r'\x1b\[(\d+);(\d+)H', after_resize)]
check('nano took the new size (SIGWINCH)',
      places and max(row for row, _ in places) <= 20 and max(column for _, column in places) <= 60 and
      max(row for row, _ in places) >= 18,
      'cursor placed at %r after the redraw' % places[:40])

type_on_serial(b'poweroff\r')
qemu_ended = True
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu_ended = False
    qemu.kill()
stop_servers()
save_log()

failed = [name for name, passed in results if not passed]
if failed or not qemu_ended:
    print('GIT TEST FAILED: %d of %d checks failed%s (serial log in %s)' %
          (len(failed), len(results), '' if qemu_ended else ', poweroff did not end the machine', serial_log))
    sys.exit(1)
print('GIT TEST PASSED: %d checks' % len(results))

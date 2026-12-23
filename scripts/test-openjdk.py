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
OpenJDK test: the openjdk port's JDK in the guest. The JDK image and
the checks (tools/OpenJdkTest: JdkCheck.java compiled with the build
machine's javac, libjnicheck.so with the system's C compiler) go on a
second disk (ext4, made with mke2fs -d); the system boots in text mode
with root on the serial console (KVM, 4 processors, 3 GiB) and runs

  - java -version, and JdkCheck hello (os.name is FreePascalOS);
  - threads (monitors, parking, executors, virtual threads), the epoll
    selector, java.net.http against a server on the build machine
    (QEMU's user network), WatchService (inotify), ProcessBuilder,
    JNI with direct buffers and Unsafe, the file system provider (mount
    table, mapped files, locks), NetworkInterface;
  - the garbage collectors (Serial, Parallel, G1) under allocation;
  - C1 alone, C2 alone and the interpreter alone giving the same
    results, implicit null checks and StackOverflowError;
  - with LWJGL_JAR (LWJGL's core jar, e.g. Minecraft's
    lwjgl-3.4.3-mojang.jar): LwjglCheck, LWJGL's Java side on its
    natives (native memory, a C call by dlsym, a closure), run as the
    launcher runs games (-Dos.name=Linux). LWJGL_NATIVES: a folder of
    natives to put on the disk (else /usr/local/lib/lwjgl/3.4.3).

    test-openjdk.py <esp-directory> <system-disk-image> [<jdk-image>]

JAVA_RELEASE=8 (make openjdk8-test) tests the openjdk8 port's JDK
instead: the checks of tools/OpenJdkTest/java8 (the same ones in Java
8's language and library, without virtual threads, java.net.http and
the Java 25 collectors' options, plus the headless AWT through
ImageIO), java -version reporting 1.8.0, and the C1, C2 and interpreter
runs as for 25. The release comes from the image's release file when
JAVA_RELEASE is not given.

The JDK image defaults to the port's stage
(build/amd64/ports/openjdk/stage/usr/local/lib/jvm/openjdk-25, or
openjdk8's .../openjdk-8);
OPENJDK_IMAGE or the third argument give another (a jdk directory of
images/). BOOT_JDK names the build machine's JDK (javac);
OPENJDK_TEST_ONLY=NAME,... runs only those checks; OPENJDK_TEST_SHELL
runs commands (separated by ";;", JAVA standing for the java program)
first and prints what they print.

OPENJDK_PACKAGE (a package file, e.g. the port's
build/amd64/ports/packages/openjdk-25.0.5.1-x86_64.pkg.tar.zst) tests
the package instead of an image: the file goes on the second disk, the
guest installs it with pkg into a root on that disk (the system disk has
no room for the JDK) and checks pkg's record of it and its links in
usr/local/bin, and every check runs the installed java. The image still
gives the JNI headers for libjnicheck.so.

Prints "OPENJDK TEST PASSED" and exits with 0 when every check passed.
"""
import glob
import http.server
import os
import re
import shutil
import socketserver
import subprocess
import sys
import threading
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
source_directory = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
java_release = os.environ.get('JAVA_RELEASE', '')
jdk_image = (sys.argv[3] if len(sys.argv) > 3 else os.environ.get('OPENJDK_IMAGE')) or \
    (os.path.join(build_directory, 'ports', 'openjdk8', 'stage', 'usr', 'local', 'lib', 'jvm', 'openjdk-8')
     if java_release == '8' else
     os.path.join(build_directory, 'ports', 'openjdk', 'stage', 'usr', 'local', 'lib', 'jvm', 'openjdk-25'))
if not java_release:
    # The image's release file: JAVA_VERSION="1.8.0_514" or "25.0.5".
    try:
        with open(os.path.join(jdk_image, 'release')) as release_file:
            release_match = re.search(r'JAVA_VERSION="(?:1\.)?(\d+)', release_file.read())
        java_release = release_match.group(1) if release_match else '25'
    except OSError:
        java_release = '25'
java8 = java_release == '8'
boot_jdk = os.environ.get('BOOT_JDK') or \
    (os.path.join(build_directory, 'ports', 'openjdk8', 'work', 'bootjdk', 'jdk8u514-b01') if java8 else
     os.path.join(build_directory, 'ports', 'openjdk', 'work', 'bootjdk', 'jdk-25.0.5.1+2'))
package = os.environ.get('OPENJDK_PACKAGE', '')
if package and not os.path.isfile(package):
    print('OPENJDK TEST FAILED: no package ' + package + ' (make port-openjdk)')
    sys.exit(1)
compiler = os.path.join(source_directory, 'build', 'toolchain', 'x86_64-freepascalos', 'bin', 'x86_64-freepascalos-gcc')

if not os.path.exists(os.path.join(jdk_image, 'bin', 'java')):
    print('OPENJDK TEST FAILED: no JDK image at ' + jdk_image + ' (make port-' + ('openjdk8' if java8 else 'openjdk') +
          ', or OPENJDK_IMAGE)')
    sys.exit(1)
if not os.path.exists(os.path.join(boot_jdk, 'bin', 'javac')):
    print('OPENJDK TEST FAILED: no build machine JDK at ' + boot_jdk + ' (make port-openjdk unpacks it, or BOOT_JDK)')
    sys.exit(1)

work = os.path.abspath(os.path.join(build_directory, 'openjdk8-test' if java8 else 'openjdk-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
shutil.copytree(esp_directory, os.path.join(work, 'esp'))
with open(os.path.join(work, 'esp', 'FreePascalOS', 'options.txt'), 'w') as options:
    options.write('mode=text autologin=root\n')
shutil.copy(system_disk, os.path.join(work, 'system.img'))

# The second disk: the JDK and the checks.
content = os.path.join(work, 'content')
checks_directory = os.path.join(content, 'check')
os.makedirs(checks_directory)
if package:
    shutil.copy(package, os.path.join(content, os.path.basename(package)))
else:
    shutil.copytree(jdk_image, os.path.join(content, 'jdk'), symlinks=True)
if java8:
    # Temurin 8's javac (no --release option before 9).
    subprocess.run([os.path.join(boot_jdk, 'bin', 'javac'), '-nowarn', '-d', checks_directory,
                    os.path.join(source_directory, 'tools', 'OpenJdkTest', 'java8', 'JdkCheck.java')], check=True)
else:
    subprocess.run([os.path.join(boot_jdk, 'bin', 'javac'), '--release', '25', '-d', checks_directory,
                    os.path.join(source_directory, 'tools', 'OpenJdkTest', 'JdkCheck.java')], check=True)
lwjgl_jar = os.environ.get('LWJGL_JAR', '')
lwjgl_natives = os.environ.get('LWJGL_NATIVES', '')
if lwjgl_jar:
    shutil.copy(lwjgl_jar, os.path.join(checks_directory, 'lwjgl.jar'))
    subprocess.run([os.path.join(boot_jdk, 'bin', 'javac'), '--release', '25', '-cp', lwjgl_jar,
                    '-d', checks_directory,
                    os.path.join(source_directory, 'tools', 'OpenJdkTest', 'LwjglCheck.java')], check=True)
    if lwjgl_natives:
        shutil.copytree(lwjgl_natives, os.path.join(checks_directory, 'lwjgl-natives'))
include_directories = [os.path.join(jdk_image, 'include')] + \
    [d for d in glob.glob(os.path.join(jdk_image, 'include', '*')) if os.path.isdir(d)]
subprocess.run([compiler, '-shared', '-fPIC', '-O2', '-o', os.path.join(checks_directory, 'libjnicheck.so')] +
               ['-I' + d for d in include_directories] +
               [os.path.join(source_directory, 'tools', 'OpenJdkTest', 'jnicheck.c')], check=True)
content_mib = int(subprocess.run(['du', '-sm', content], capture_output=True, text=True).stdout.split()[0])
if package:
    # Room for the installed JDK beside its package.
    content_mib += 3 * int(subprocess.run(['du', '-sm', jdk_image], capture_output=True,
                                          text=True).stdout.split()[0]) // 2
jdk_disk = os.path.join(work, 'jdk.img')
subprocess.run(['mke2fs', '-q', '-F', '-t', 'ext4', '-L', 'JDKTEST', '-d', content, '-E', 'root_owner=0:0',
                jdk_disk, str(content_mib + content_mib // 4 + 64) + 'M'], check=True)
shutil.rmtree(content)

# The page java.net.http fetches.
page_directory = os.path.join(work, 'page')
os.makedirs(page_directory)
with open(os.path.join(page_directory, 'index.html'), 'w') as page:
    page.write('<html><body>openjdk-test-page ' + 'x' * 20000 + '</body></html>\n')


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *arguments, **keywords):
        super().__init__(*arguments, directory=page_directory, **keywords)

    def log_message(self, *arguments):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


page_server = Server(('127.0.0.1', 0), QuietHandler)
page_port = page_server.server_address[1]
threading.Thread(target=page_server.serve_forever, daemon=True).start()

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
    '-m', '3G', '-smp', '4',
    '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
    '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
    '-drive', 'format=raw,file=fat:rw:' + os.path.join(work, 'esp'),
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-drive', 'if=none,id=jdk,format=raw,cache=unsafe,file=' + jdk_disk,
    '-device', 'virtio-blk-pci,drive=jdk',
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


def give_up(message):
    save_log()
    print('OPENJDK TEST FAILED: ' + message + ' (serial log in ' + serial_log + ')')
    qemu.kill()
    page_server.shutdown()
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
            time.sleep(0.005)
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
        print('  ' + detail.strip()[-2000:].replace('\n', '\n  '))
    sys.stdout.flush()


if not wait_for('fpos:/$ ', 180):
    give_up('the shell did not start')

# Where the JDK's disk is mounted. Only a folder the guest says exists
# counts: boot messages can split the echoed command line.
volume = ''
listing = ''
deadline = time.time() + 60
while not volume and time.time() < deadline:
    marker = '$d/' + os.path.basename(package) if package else '$d/jdk/bin/java'
    listing = shell('for d in /volumes/* /disk*; do if test -e ' + marker + '; then echo JDK-AT=$d; fi; done', 30)
    for match in re.finditer(r'JDK-AT=(/\S+)', listing):
        if '$' not in match.group(1):
            volume = match.group(1)
            break
    if not volume:
        time.sleep(1)
if not volume:
    give_up('the JDK disk is not mounted: ' + listing)
java = volume + '/jdk/bin/java'
if package:
    root = volume + '/root'
    installed = shell('mkdir -p ' + root + ' && pkg -r ' + root + ' install ' + volume + '/' +
                      os.path.basename(package) + ' && echo PKG-INSTALLED', 900)
    check('pkg install', 'PKG-INSTALLED' in installed, installed)
    info = shell('pkg -r ' + root + ' info openjdk', 60)
    check('pkg info', '25.0.5.1' in info, info)
    links = shell('for t in java javac jar jshell jlink jcmd jps jstack keytool; do test -x ' + root +
                  '/usr/local/bin/$t && echo LINK-OK-$t; done', 60)
    check('tools linked in usr/local/bin', len(set(re.findall(r'LINK-OK-(\w+)', links))) == 9, links)
    java = root + '/usr/local/bin/java'
shell('cd ' + volume + '/check')


# OPENJDK_TEST_ONLY=name,name: only those checks (while fixing one).
only = [name for name in os.environ.get('OPENJDK_TEST_ONLY', '').split(',') if name]


def run_check(name, options='', arguments='', seconds=300):
    if only and name not in only:
        return ''
    output = shell(java + ' ' + options + ' -cp . -Djava.library.path=. JdkCheck ' + name + ' ' + arguments,
                   seconds)
    label = name + (' (' + options.strip() + ')' if options.strip() else '')
    check(label, 'CHECK ' + name + ' ok' in output, output)
    return output


# OPENJDK_TEST_SHELL: commands to run first and show (while fixing one).
for command in [c for c in os.environ.get('OPENJDK_TEST_SHELL', '').split(';;') if c]:
    print('$ ' + command + '\n' + shell(command.replace('JAVA', java), 300))

version = shell(java + ' -version 2>&1', 120)
if java8:
    check('java -version', 'OpenJDK' in version and 'version "1.8.0_514"' in version, version)
else:
    check('java -version', 'OpenJDK' in version and '25.0.5' in version, version)
run_check('hello')
run_check('threads')
run_check('selector')
run_check('http', arguments='http://10.0.2.2:%d/index.html' % page_port)
run_check('watch', arguments='/tmp')
run_check('process')
run_check('jni')
run_check('files', arguments='.')
run_check('interfaces')
run_check('gc', '-XX:+UseSerialGC -Xmx256m')
run_check('gc', '-XX:+UseParallelGC -Xmx256m')
run_check('gc', '-XX:+UseG1GC -Xmx256m')
if java8:
    # Minecraft 1.12's launcher profile: CMS, and the headless AWT.
    run_check('gc', '-XX:+UseConcMarkSweepGC -XX:+UseParNewGC -Xmx256m')
    run_check('awt', '-Djava.awt.headless=true')
run_check('compile', '-Xint')
run_check('compile', '-XX:TieredStopAtLevel=1')
run_check('compile', '-XX:-TieredCompilation')
run_check('nullchecks', '-XX:-TieredCompilation')
run_check('nullchecks', '-XX:TieredStopAtLevel=1')
run_check('stackoverflow')
run_check('stackoverflow', '-XX:-TieredCompilation')
if lwjgl_jar and (not only or 'lwjgl' in only):
    natives = volume + '/check/lwjgl-natives' if lwjgl_natives else '/usr/local/lib/lwjgl/3.4.3'
    for options in ['', '-XX:-TieredCompilation']:
        output = shell(java + ' ' + options + ' -Dos.name=Linux -Dorg.lwjgl.librarypath=' + natives +
                       ' -Dorg.lwjgl.system.allocator=system --enable-native-access=ALL-UNNAMED'
                       ' -cp lwjgl.jar:. LwjglCheck', 300)
        check('lwjgl' + (' (' + options + ')' if options else ''), 'CHECK lwjgl ok' in output, output)

type_on_serial(b'poweroff\r')
qemu_ended = True
try:
    qemu.wait(60)
except subprocess.TimeoutExpired:
    qemu_ended = False
    qemu.kill()
page_server.shutdown()
save_log()

failed = [name for name, passed in results if not passed]
if failed or not qemu_ended:
    print('OPENJDK TEST FAILED: %d of %d checks failed%s (serial log in %s)' %
          (len(failed), len(results), '' if qemu_ended else ', poweroff did not end the machine', serial_log))
    sys.exit(1)
print('OPENJDK TEST PASSED: %d checks' % len(results))

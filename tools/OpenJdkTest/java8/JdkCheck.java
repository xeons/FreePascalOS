// FreePascalOS
// Copyright (C) 2026 Brandon Scott
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// The openjdk8 port's checks in the guest (scripts/test-openjdk.py runs
// them when the JDK is Java 8): the checks of ../JdkCheck.java in Java 8's
// language and library (no virtual threads, java.net.http, ProcessHandle
// or Files.writeString), plus the headless AWT that Minecraft 1.12 and
// older use (images through ImageIO). java JdkCheck NAME [ARGUMENTS] runs
// one and prints "CHECK NAME ok ..." or "CHECK NAME FAILED ...".

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.ByteArrayOutputStream;
import java.io.ByteArrayInputStream;
import java.lang.reflect.Field;
import java.net.Inet6Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URI;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.ByteBuffer;
import java.nio.MappedByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.SelectionKey;
import java.nio.channels.Selector;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileStore;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardOpenOption;
import java.nio.file.StandardWatchEventKinds;
import java.nio.file.WatchEvent;
import java.nio.file.WatchKey;
import java.nio.file.WatchService;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.LockSupport;

public class JdkCheck {

    static void pass(String name, String detail) {
        System.out.println("CHECK " + name + " ok " + detail);
    }

    static void fail(String name, String detail) {
        System.out.println("CHECK " + name + " FAILED " + detail);
    }

    static void expect(String name, boolean condition, String detail) {
        if (condition) {
            pass(name, detail);
        } else {
            fail(name, detail);
        }
    }

    public static void main(String[] arguments) throws Exception {
        String name = arguments.length > 0 ? arguments[0] : "hello";
        try {
            switch (name) {
                case "hello": hello(); break;
                case "threads": threads(); break;
                case "selector": selector(); break;
                case "http": http(arguments[1]); break;
                case "watch": watch(arguments[1]); break;
                case "process": process(); break;
                case "jni": jni(); break;
                case "gc": gc(); break;
                case "compile": compile(); break;
                case "nullchecks": nullChecks(); break;
                case "stackoverflow": stackOverflow(); break;
                case "files": files(arguments[1]); break;
                case "interfaces": interfaces(); break;
                case "awt": awt(); break;
                default: fail(name, "no such check");
            }
        } catch (Throwable problem) {
            fail(name, problem.toString());
            problem.printStackTrace(System.out);
        }
    }

    // The system's name as the JDK reports it, and the VM's.
    static void hello() {
        String os = System.getProperty("os.name");
        String vm = System.getProperty("java.vm.name");
        System.out.println("Hello from Java " + System.getProperty("java.version") + " on " + os + " "
                + System.getProperty("os.version") + " (" + System.getProperty("os.arch") + "), " + vm);
        expect("hello", "FreePascalOS".equals(os) && vm.contains("Server VM"), os + " / " + vm);
    }

    // Many threads, monitors, parking, an executor and futures.
    static void threads() throws Exception {
        final int threadCount = 32;
        final int increments = 20000;
        final Object lock = new Object();
        final long[] counter = new long[1];
        AtomicLong atomic = new AtomicLong();
        List<Thread> threads = new ArrayList<>();
        CountDownLatch start = new CountDownLatch(1);
        for (int i = 0; i < threadCount; i++) {
            Thread thread = new Thread(() -> {
                try {
                    start.await();
                } catch (InterruptedException e) {
                    return;
                }
                for (int j = 0; j < increments; j++) {
                    synchronized (lock) {
                        counter[0]++;
                    }
                    atomic.incrementAndGet();
                    if ((j & 1023) == 0) {
                        Thread.yield();
                    }
                }
            }, "worker-" + i);
            threads.add(thread);
            thread.start();
        }
        start.countDown();
        for (Thread thread : threads) {
            thread.join();
        }
        // wait and notify across threads.
        final boolean[] ready = new boolean[1];
        Thread waiter = new Thread(() -> {
            synchronized (lock) {
                while (!ready[0]) {
                    try {
                        lock.wait();
                    } catch (InterruptedException e) {
                        return;
                    }
                }
            }
        });
        waiter.start();
        Thread.sleep(50);
        synchronized (lock) {
            ready[0] = true;
            lock.notifyAll();
        }
        waiter.join(10000);
        // Parking with a time-out comes back on time.
        long before = System.nanoTime();
        LockSupport.parkNanos(20_000_000L);
        long parked = System.nanoTime() - before;
        ExecutorService pool = Executors.newFixedThreadPool(8);
        List<Future<Long>> sums = new ArrayList<>();
        for (int i = 0; i < 64; i++) {
            final long base = i;
            sums.add(pool.submit(() -> {
                long sum = 0;
                for (long k = 0; k < 100000; k++) {
                    sum += k ^ base;
                }
                return sum;
            }));
        }
        long total = 0;
        for (Future<Long> sum : sums) {
            total += sum.get();
        }
        CompletableFuture<String> chain = CompletableFuture.supplyAsync(() -> "a", pool)
                .thenApplyAsync(s -> s + "b", pool).thenCombine(CompletableFuture.supplyAsync(() -> "c"), String::concat);
        String chained = chain.get(10, TimeUnit.SECONDS);
        pool.shutdown();
        boolean finished = pool.awaitTermination(10, TimeUnit.SECONDS);
        long expected = (long) threadCount * increments;
        expect("threads", counter[0] == expected && atomic.get() == expected && !waiter.isAlive()
                && parked >= 19_000_000L && parked < 2_000_000_000L && total > 0 && "abc".equals(chained)
                && finished,
                "monitor " + counter[0] + ", atomic " + atomic.get() + ", parked " + parked / 1000 + " us, chain "
                + chained);
    }

    // A selector (epoll) over a local echo server and a client.
    static void selector() throws Exception {
        try (Selector selector = Selector.open();
                ServerSocketChannel server = ServerSocketChannel.open()) {
            server.bind(new InetSocketAddress("127.0.0.1", 0));
            server.configureBlocking(false);
            server.register(selector, SelectionKey.OP_ACCEPT);
            int port = ((InetSocketAddress) server.getLocalAddress()).getPort();
            final int clients = 8;
            final int rounds = 50;
            ExecutorService pool = Executors.newFixedThreadPool(clients);
            List<Future<Integer>> results = new ArrayList<>();
            for (int c = 0; c < clients; c++) {
                final int id = c;
                results.add(pool.submit(() -> {
                    int good = 0;
                    try (SocketChannel client = SocketChannel.open(new InetSocketAddress("127.0.0.1", port))) {
                        for (int r = 0; r < rounds; r++) {
                            String message = "client " + id + " round " + r + "\n";
                            client.write(ByteBuffer.wrap(message.getBytes(StandardCharsets.UTF_8)));
                            ByteBuffer answer = ByteBuffer.allocate(message.length());
                            while (answer.hasRemaining()) {
                                if (client.read(answer) < 0) {
                                    return good;
                                }
                            }
                            if (new String(answer.array(), StandardCharsets.UTF_8).equals(message)) {
                                good++;
                            }
                        }
                    }
                    return good;
                }));
            }
            int closed = 0;
            long deadline = System.currentTimeMillis() + 60000;
            while (closed < clients && System.currentTimeMillis() < deadline) {
                selector.select(1000);
                for (SelectionKey key : selector.selectedKeys()) {
                    if (key.isAcceptable()) {
                        SocketChannel accepted = server.accept();
                        if (accepted != null) {
                            accepted.configureBlocking(false);
                            accepted.register(selector, SelectionKey.OP_READ, ByteBuffer.allocate(4096));
                        }
                    } else if (key.isReadable()) {
                        SocketChannel channel = (SocketChannel) key.channel();
                        ByteBuffer buffer = (ByteBuffer) key.attachment();
                        int count = channel.read(buffer);
                        if (count < 0) {
                            key.cancel();
                            channel.close();
                            closed++;
                            continue;
                        }
                        buffer.flip();
                        channel.write(buffer);
                        buffer.compact();
                    }
                }
                selector.selectedKeys().clear();
            }
            int good = 0;
            for (Future<Integer> result : results) {
                good += result.get(30, TimeUnit.SECONDS);
            }
            pool.shutdown();
            expect("selector", good == clients * rounds, good + " of " + clients * rounds + " echoes");
        }
    }

    // HttpURLConnection against the host (QEMU's user network), from
    // several threads at once.
    static String fetch(String url) throws Exception {
        HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
        connection.setConnectTimeout(20000);
        connection.setReadTimeout(30000);
        try (InputStream input = connection.getInputStream()) {
            return connection.getResponseCode() + " " + new String(readAll(input), StandardCharsets.UTF_8);
        } finally {
            connection.disconnect();
        }
    }

    static void http(String url) throws Exception {
        String first = fetch(url);
        ExecutorService pool = Executors.newFixedThreadPool(4);
        List<Future<String>> futures = new ArrayList<>();
        for (int i = 0; i < 4; i++) {
            futures.add(pool.submit(() -> fetch(url)));
        }
        int same = 0;
        for (Future<String> future : futures) {
            if (future.get(60, TimeUnit.SECONDS).equals(first)) {
                same++;
            }
        }
        pool.shutdown();
        expect("http", first.startsWith("200 ") && first.contains("openjdk-test-page") && same == 4,
                first.length() + " characters, " + same + " in parallel");
    }

    // inotify through WatchService.
    static void watch(String directory) throws Exception {
        Path folder = Files.createTempDirectory(Paths.get(directory), "watch");
        try (WatchService watcher = FileSystems.getDefault().newWatchService()) {
            folder.register(watcher, StandardWatchEventKinds.ENTRY_CREATE, StandardWatchEventKinds.ENTRY_MODIFY,
                    StandardWatchEventKinds.ENTRY_DELETE);
            Path file = folder.resolve("watched.txt");
            Files.write(file, "one".getBytes(StandardCharsets.UTF_8));
            Files.write(file, "two".getBytes(StandardCharsets.UTF_8), StandardOpenOption.APPEND);
            Files.delete(file);
            Set<String> seen = new HashSet<>();
            long deadline = System.currentTimeMillis() + 20000;
            while (seen.size() < 3 && System.currentTimeMillis() < deadline) {
                WatchKey key = watcher.poll(1, TimeUnit.SECONDS);
                if (key == null) {
                    continue;
                }
                for (WatchEvent<?> event : key.pollEvents()) {
                    if ("watched.txt".equals(String.valueOf(event.context()))) {
                        seen.add(event.kind().name());
                    }
                }
                key.reset();
            }
            expect("watch", seen.size() == 3, "events " + new java.util.TreeSet<>(seen));
        } finally {
            Files.deleteIfExists(folder);
        }
    }

    static byte[] readAll(InputStream input) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        for (int count; (count = input.read(buffer)) > 0; ) {
            bytes.write(buffer, 0, count);
        }
        return bytes.toByteArray();
    }

    static String outputOf(ProcessBuilder builder) throws Exception {
        Process process = builder.start();
        String text = new String(readAll(process.getInputStream()), StandardCharsets.UTF_8).trim();
        return text + "/" + process.waitFor();
    }

    // ProcessBuilder (fork and exec through jspawnhelper's Java 8 sibling), pipes and exit codes.
    static void process() throws Exception {
        String plain = outputOf(new ProcessBuilder("/bin/echo", "plain"));
        // A child that ends at once: its output is drained from the pipe
        // by FIONREAD when the reaper sees it end.
        int quickOutputs = 0;
        for (int i = 0; i < 8; i++) {
            if (("again" + i + "/0").equals(outputOf(new ProcessBuilder("/bin/echo", "again" + i)))) {
                quickOutputs++;
            }
        }
        String merged = outputOf(new ProcessBuilder("/bin/sh", "-c", "echo out; echo err 1>&2").redirectErrorStream(true));
        Process echo = new ProcessBuilder("/bin/echo", "from", "a", "child").redirectErrorStream(true).start();
        String output;
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(echo.getInputStream()))) {
            output = reader.readLine();
        }
        int echoExit = echo.waitFor();
        Process failing = new ProcessBuilder("/bin/sh", "-c", "exit 7").start();
        int failingExit = failing.waitFor();
        // Input through a pipe.
        Process cat = new ProcessBuilder("/bin/cat").start();
        cat.getOutputStream().write("piped text\n".getBytes(StandardCharsets.UTF_8));
        cat.getOutputStream().close();
        String catOutput = new String(readAll(cat.getInputStream()), StandardCharsets.UTF_8).trim();
        cat.waitFor();
        // The environment reaches the child.
        ProcessBuilder environment = new ProcessBuilder("/bin/sh", "-c", "echo $JDK_CHECK_VALUE");
        environment.environment().put("JDK_CHECK_VALUE", "forty-two");
        Process envProcess = environment.start();
        String envOutput = new String(readAll(envProcess.getInputStream()), StandardCharsets.UTF_8).trim();
        envProcess.waitFor();
        long pid = Long.parseLong(java.lang.management.ManagementFactory.getRuntimeMXBean().getName().split("@")[0]);
        expect("process", "plain/0".equals(plain) && quickOutputs == 8 && merged.contains("out") && merged.contains("err")
                && "from a child".equals(output) && echoExit == 0 && failingExit == 7
                && "piped text".equals(catOutput) && "forty-two".equals(envOutput) && pid > 0,
                "echo '" + output + "' " + echoExit + ", sh " + failingExit + ", cat '" + catOutput + "', env '"
                + envOutput + "', pid " + pid);
    }

    // JNI: a library of ours loaded with System.loadLibrary (dlopen),
    // calls both ways, a direct buffer's address, Unsafe.
    static native int add(int a, int b);
    static native long sumDirectBuffer(ByteBuffer buffer);
    static native int callBack(Runnable runnable);

    static int calledBack;

    static void jni() throws Exception {
        System.loadLibrary("jnicheck");
        int sum = add(40, 2);
        ByteBuffer direct = ByteBuffer.allocateDirect(1024);
        long expected = 0;
        for (int i = 0; i < 1024; i++) {
            direct.put(i, (byte) i);
            expected += (byte) i;
        }
        long nativeSum = sumDirectBuffer(direct);
        int callbackResult = callBack(() -> calledBack++);
        Field field = Class.forName("sun.misc.Unsafe").getDeclaredField("theUnsafe");
        field.setAccessible(true);
        sun.misc.Unsafe unsafe = (sun.misc.Unsafe) field.get(null);
        long memory = unsafe.allocateMemory(64);
        unsafe.putLong(memory + 8, 0x1122334455667788L);
        long readBack = unsafe.getLong(memory + 8);
        unsafe.freeMemory(memory);
        expect("jni", sum == 42 && nativeSum == expected && callbackResult == 3 && calledBack == 3
                && readBack == 0x1122334455667788L,
                "add " + sum + ", direct sum " + nativeSum + "/" + expected + ", callbacks " + calledBack);
    }

    // Allocation and collection under whichever collector the VM runs.
    static final class Node {
        final long value;
        Node next;
        byte[] payload;

        Node(long value) {
            this.value = value;
        }
    }

    static void gc() {
        long checksum = 0;
        List<Node> survivors = new ArrayList<>();
        for (int round = 0; round < 200; round++) {
            Node head = null;
            for (int i = 0; i < 5000; i++) {
                Node node = new Node(round * 5000L + i);
                node.payload = new byte[(i % 7) * 16];
                node.next = head;
                head = node;
            }
            for (Node node = head; node != null; node = node.next) {
                checksum += node.value;
            }
            if (round % 10 == 0) {
                survivors.add(head);
            }
            if (round % 50 == 0) {
                System.gc();
            }
        }
        long survivorSum = 0;
        for (Node head : survivors) {
            for (Node node = head; node != null; node = node.next) {
                survivorSum += node.value;
            }
        }
        long expectedChecksum = 0;
        for (long v = 0; v < 200L * 5000; v++) {
            expectedChecksum += v;
        }
        long expectedSurvivors = 0;
        for (int round = 0; round < 200; round += 10) {
            for (int i = 0; i < 5000; i++) {
                expectedSurvivors += round * 5000L + i;
            }
        }
        String collectors = String.join(",", java.lang.management.ManagementFactory.getGarbageCollectorMXBeans()
                .stream().map(bean -> bean.getName() + "=" + bean.getCollectionCount()).collect(Collectors.toList()));
        expect("gc", checksum == expectedChecksum && survivorSum == expectedSurvivors,
                "checksum " + checksum + ", survivors " + survivorSum + ", " + collectors);
    }

    // Hot methods compiled by C1 and C2 give the interpreter's results.
    static long mix(long seed, int rounds) {
        long value = seed;
        for (int i = 0; i < rounds; i++) {
            value = value * 6364136223846793005L + 1442695040888963407L;
            value ^= (value >>> 29);
            if ((value & 3) == 0) {
                value += i;
            }
        }
        return value;
    }

    static double floating(int rounds) {
        double total = 0;
        for (int i = 1; i <= rounds; i++) {
            total += Math.sqrt(i) / (1.0 + Math.sin(i) * Math.sin(i));
        }
        return total;
    }

    static int vectorizable(int[] a, int[] b) {
        int sum = 0;
        for (int i = 0; i < a.length; i++) {
            a[i] = a[i] * 3 + b[i];
            sum += a[i];
        }
        return sum;
    }

    static void compile() {
        long first = mix(12345, 1000);
        double firstFloating = floating(1000);
        long last = 0;
        double lastFloating = 0;
        for (int i = 0; i < 20000; i++) {
            last = mix(12345, 1000);
            lastFloating = floating(1000);
        }
        int[] a = new int[4096];
        int[] b = new int[4096];
        for (int i = 0; i < a.length; i++) {
            b[i] = i;
        }
        int sum = 0;
        for (int i = 0; i < 2000; i++) {
            java.util.Arrays.fill(a, 1);
            sum = vectorizable(a, b);
        }
        int expectedSum = 0;
        for (int i = 0; i < 4096; i++) {
            expectedSum += 3 + i;
        }
        expect("compile", first == last && Double.compare(firstFloating, lastFloating) == 0 && sum == expectedSum,
                "mix " + Long.toHexString(last) + ", floating " + lastFloating + ", vector " + sum);
    }

    // Null pointers in compiled code: the VM's signal handler turns the
    // fault into NullPointerException.
    static final class Box {
        int value;
    }

    static int readValue(Box box) {
        return box.value;
    }

    static void nullChecks() {
        Box[] boxes = new Box[16];
        for (int i = 0; i < boxes.length; i++) {
            boxes[i] = (i % 4 == 0) ? null : new Box();
            if (boxes[i] != null) {
                boxes[i].value = i;
            }
        }
        long sum = 0;
        long caught = 0;
        for (int round = 0; round < 200000; round++) {
            Box box = boxes[round & 15];
            try {
                sum += readValue(box);
            } catch (NullPointerException e) {
                caught++;
            }
        }
        // A division by zero, also from the signal handler.
        int zeros = 0;
        for (int i = 0; i < 100000; i++) {
            try {
                zeros += 10 / (i % 2);
            } catch (ArithmeticException e) {
                zeros++;
            }
        }
        expect("nullchecks", caught == 50000 && sum > 0 && zeros > 0, caught + " null pointers caught, sum " + sum);
    }

    // Deep recursion ends in StackOverflowError and the thread goes on.
    static int depth;

    static void recurse() {
        depth++;
        recurse();
    }

    static void stackOverflow() throws Exception {
        int[] depths = new int[3];
        for (int i = 0; i < depths.length; i++) {
            depth = 0;
            try {
                recurse();
            } catch (StackOverflowError e) {
                depths[i] = depth;
            }
        }
        // And on a thread with a small stack.
        final int[] threadDepth = new int[1];
        Thread small = new Thread(null, () -> {
            depth = 0;
            try {
                recurse();
            } catch (StackOverflowError e) {
                threadDepth[0] = depth;
            }
        }, "small-stack", 256 * 1024);
        small.start();
        small.join();
        expect("stackoverflow", depths[0] > 1000 && depths[2] > 1000 && threadDepth[0] > 100,
                "depths " + depths[0] + ", " + depths[2] + ", small thread " + threadDepth[0]);
    }

    // The file system provider: stores (the mount table), attributes,
    // locks, memory-mapped files, directory walks.
    static void files(String directory) throws Exception {
        List<String> stores = new ArrayList<>();
        for (FileStore store : FileSystems.getDefault().getFileStores()) {
            stores.add(store + ":" + store.type());
        }
        Path folder = Files.createTempDirectory(Paths.get(directory), "files");
        Path file = folder.resolve("data.bin");
        long mappedSum = 0;
        boolean locked;
        try (FileChannel channel = FileChannel.open(file, StandardOpenOption.CREATE, StandardOpenOption.READ,
                StandardOpenOption.WRITE)) {
            MappedByteBuffer map = channel.map(FileChannel.MapMode.READ_WRITE, 0, 65536);
            for (int i = 0; i < 65536; i++) {
                map.put(i, (byte) (i * 31));
            }
            map.force();
            for (int i = 0; i < 65536; i++) {
                mappedSum += map.get(i);
            }
            try (FileLock lock = channel.lock(0, 100, false)) {
                locked = lock.isValid();
            }
        }
        long expected = 0;
        for (int i = 0; i < 65536; i++) {
            expected += (byte) (i * 31);
        }
        byte[] written = Files.readAllBytes(file);
        FileStore here;
        try {
            here = Files.getFileStore(file);
        } catch (IOException e) {
            throw new IOException(e.getMessage() + " for " + file.toRealPath() + "; stores " + stores, e);
        }
        long free = here.getUsableSpace();
        Files.createDirectories(folder.resolve("a/b/c"));
        Files.write(folder.resolve("a/b/c/leaf.txt"), "leaf".getBytes(StandardCharsets.UTF_8));
        long walked;
        try (Stream<Path> stream = Files.walk(folder)) {
            walked = stream.count();
        }
        java.nio.file.attribute.PosixFileAttributes attributes = Files.readAttributes(file, java.nio.file.attribute.PosixFileAttributes.class);
        try (Stream<Path> stream = Files.walk(folder)) {
            List<Path> paths = stream.collect(Collectors.toList());
            Collections.reverse(paths);
            for (Path path : paths) {
                Files.delete(path);
            }
        }
        expect("files", !stores.isEmpty() && mappedSum == expected && written.length == 65536 && locked
                && walked == 6 && free > 0 && attributes.size() == 65536,
                "stores " + stores + ", this one " + here.name() + " (" + here.type() + "), free " + free / 1024
                + " KiB, walked " + walked + ", owner " + attributes.owner().getName());
    }

    // NetworkInterface (getifaddrs and ioctls).
    static void interfaces() throws Exception {
        List<String> names = new ArrayList<>();
        boolean loopback = false;
        boolean withAddress = false;
        boolean withIpv6 = false;
        for (NetworkInterface item : Collections.list(NetworkInterface.getNetworkInterfaces())) {
            names.add(item.getName() + (item.isUp() ? "+" : "-") + item.getInterfaceAddresses().size());
            for (InterfaceAddress address : item.getInterfaceAddresses()) {
                if (address.getAddress() instanceof Inet6Address) {
                    withIpv6 = true;
                }
            }
            if (item.isLoopback() && item.isUp()) {
                loopback = true;
            }
            if (!item.isLoopback() && !item.getInterfaceAddresses().isEmpty()) {
                withAddress = true;
            }
        }
        // IPv6 too: a socket to the loopback's ::1.
        boolean ipv6Socket = false;
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName("::1"));
             Socket client = new Socket(InetAddress.getByName("::1"), server.getLocalPort());
             Socket accepted = server.accept()) {
            client.getOutputStream().write(6);
            ipv6Socket = accepted.getInputStream().read() == 6;
        }
        expect("interfaces", loopback && withAddress && withIpv6 && ipv6Socket,
                names + ", IPv6 addresses " + withIpv6 + ", IPv6 socket " + ipv6Socket);
    }

    // The headless AWT as Minecraft 1.12 and older use it: images drawn
    // with Java 2D, written and read by ImageIO (PNG), and the clipboard
    // refused with HeadlessException.
    static void awt() throws Exception {
        boolean headless = java.awt.GraphicsEnvironment.isHeadless();
        java.awt.image.BufferedImage image = new java.awt.image.BufferedImage(64, 32,
                java.awt.image.BufferedImage.TYPE_INT_ARGB);
        java.awt.Graphics2D graphics = image.createGraphics();
        graphics.setColor(new java.awt.Color(0x20, 0x80, 0xe0));
        graphics.fillRect(0, 0, 64, 32);
        graphics.setColor(java.awt.Color.WHITE);
        graphics.fillOval(16, 4, 24, 24);
        graphics.dispose();
        ByteArrayOutputStream png = new ByteArrayOutputStream();
        boolean written = javax.imageio.ImageIO.write(image, "png", png);
        java.awt.image.BufferedImage back = javax.imageio.ImageIO.read(new ByteArrayInputStream(png.toByteArray()));
        boolean same = back != null && back.getWidth() == 64 && back.getRGB(1, 1) == image.getRGB(1, 1)
                && back.getRGB(28, 16) == 0xffffffff;
        String clipboard;
        try {
            java.awt.Toolkit.getDefaultToolkit().getSystemClipboard();
            clipboard = "given";
        } catch (java.awt.HeadlessException e) {
            clipboard = "headless";
        }
        expect("awt", headless && written && same && "headless".equals(clipboard),
                "headless " + headless + ", PNG " + png.size() + " bytes, read back " + same + ", clipboard " + clipboard);
    }
}

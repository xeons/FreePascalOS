# Compression and archives

<!-- summary: libcompression, libarchive -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Compression

**libcompression** (`userland/lib/compression`, units `Compression.*`)
is deflate (RFC 1951) both ways, with the zlib (RFC 1950) and gzip
(RFC 1952) wrappers and their checksums, and brotli (RFC 7932) and
Zstandard (RFC 8878) decompression. It needs only libsystem. libimage
uses it for PNG and TIFF, gzip for .gz files, libhttp for content
codings.

```
  Compression.Buffers   CompressZlib, DecompressGzip, ... on TBytes (raise)
  Compression.Streams   TDecompressionStream, TCompressionStream over a TStream
=========== streaming, any piece sizes, errors as codes ====================
  Compression.Inflater  TInflater: raw, zlib, gzip (several members), or
                        whichever the header says; checks every checksum
  Compression.Deflater  TDeflater: levels 0-9, raw, zlib or gzip
  Compression.InflateEngine   blocks, codes, history; fast loop
  Compression.HuffmanDecoding two-level lookup tables
  Compression.DeflateEngine   greedy and lazy matching, stored blocks
  Compression.MatchFinder     hash chains over two windows
  Compression.DeflateBlocks   stored, fixed or dynamic, the smallest
  Compression.HuffmanEncoding lengths limited to 15 (7), canonical codes
  Compression.BitWriter  Compression.ZlibFormat  Compression.GzipFormat
  Compression.Checksums (Adler-32, CRC-32)  Compression.DeflateFormat
  Compression.Formats  Compression.Errors
=========== streaming decoders, one interface ==============================
  Compression.StreamingDecoders  TStreamingDecoder (TInflater's contract)
  Compression.InflatingDecoders  TInflatingDecoder: a TInflater behind it
  Compression.BrotliDecoder   TBrotliDecoder: steps, undone at a short read
  Compression.BrotliMetaBlocks  BrotliPrefixCodes  BrotliContextMaps
  Compression.BrotliBitReader  carry for the bytes of an unfinished step
  Compression.BrotliDictionary (+ BrotliDictionaryData.inc, checked in)
  Compression.BrotliTransforms  BrotliTables (lengths, context lookup)
  Compression.ZstdDecoder     TZstdDecoder: frames, skippable, blocks
  Compression.ZstdLiterals  ZstdHuffman  ZstdSequences  ZstdFrames
  Compression.FiniteStateEntropy  ZstdBitReaders  XxHash64
  Compression.OutputWindows   the ring both write into, grown on demand
=========== libsystem ======================================================
```

**Decompressing.** `TInflater` is fed with `SetInput` and emptied by
`Decompress(Output, Capacity, Written)`, which says why it stopped:
it needs input, the output is full, the data has finished, or it
failed (`Error`, a `TCompressionError`). The decoder
(`Compression.InflateEngine`) is a state machine that can stop
wherever the input runs out - in a block header, among a dynamic
block's code lengths, between a length and its distance, in the
middle of a copy - and go on with the next piece. Output goes into a
96 KiB history (32 KiB that matches reach back into, 64 KiB of room)
that the caller empties; the last 32 KiB slide to the front once all
of it is taken. While 8 bytes of input and a whole match's room are
left, a tight loop decodes: it refills a 64-bit bit buffer eight bytes
at a time (56 bits, enough for a length and a distance with their
extra bits) and looks codes up in two-level tables
(`Compression.HuffmanDecoding`: 10 bits for literals and lengths, 8
for distances; longer codes in subtables), without a check per bit.
Codes are checked as zlib checks them (no over-subscribed code; an
incomplete one only as a single one-bit code), as are the code length
repeats, symbols 286, 287, 30 and 31, the end of block code, stored
lengths and every distance against the output so far; the first error
stops the decoder. The wrappers are checked as they arrive: the zlib
header (with a preset dictionary only when one was given: see below)
and Adler-32; the gzip header byte by
byte (extra field, name, comment, header CRC; `GzipHeader` has them),
CRC-32 and length; members follow one another as one output, and
anything else after a member is trailing data.

**Compressing.** `TDeflater` takes input with `SetInput` and gives
output with `Compress(Output, Capacity, Written, Finish)`. Input goes
into a buffer of two windows (`Compression.MatchFinder`); each
position is put on a hash chain of its next three bytes, and a search
walks back along it (comparing eight bytes at a time) as far as the
level allows. The levels are zlib's, with its limits: 0 stores, 1 to 3
take the longest match greedily, 4 to 9 take a match only when the
next position does not start a longer one. 32768 symbols make a block,
which `Compression.DeflateBlocks` sends stored, with the fixed codes
or with codes of its own (Huffman lengths limited to 15, the code
lengths run-length coded and limited to 7), whichever is smallest
counted to the bit. A block of incompressible data goes out before the
window slides away from its start, so that it can still be stored.

**Dictionaries and flushes.** `SetDictionary` before the first byte
gives raw or zlib data a preset dictionary: the deflater puts its last
32 KiB into the window as if they had just been coded (and zlib's
header gets FDICT and the dictionary's Adler-32), the inflater puts it
into the history before the first block. A zlib stream that asks for a
dictionary fails with `CompressionErrorPresetDictionary` when none was
given (`DictionaryId` names it) and `CompressionErrorDictionaryMismatch`
when another was. `Compress` with a `TDeflateFlush` flushes: `FlushSync`
codes everything taken so far and ends it with an empty stored block
(00 00 FF FF), so the receiver can decompress all of it now;
`FlushFull` also empties the hash chains, so nothing after refers to
anything before and decompression can start there; asking again
without new input adds nothing. The inflater needs nothing for them:
everything before a flush point comes out as soon as the input up to it
is in. `TCompressionStream.Flush` does the same for streams.

**The convenience layer.** `Compression.Buffers` does whole arrays in
one call and raises `ECompressionError` (with the code): decompression
is strict about cut off data and trailing bytes and can be bounded
(`MaximumSize`). `Compression.Streams` puts both directions behind a
`TStream`.

**Brotli and Zstandard.** `TBrotliDecoder` and `TZstdDecoder` decompress
with `TInflater`'s contract behind `TStreamingDecoder` (`SetInput`,
`Decompress`, `Finished`, `Error`, `InputRemaining`), as does
`TInflatingDecoder` around a `TInflater`, so libhttp drives all four
codings alike. Both write into a `TOutputWindow`: a ring that is a
power of two of at least the stream's window, starting at 64 KiB and
doubling with the output (only while it has not wrapped, so growing is
one reallocation), never beyond the window, so a short response never
takes the 16 MiB a brotli stream may ask for; output leaves it as far
as the caller's buffer goes, and decoding stops when what is not taken
would be overwritten.

Brotli is decoded in steps small enough to read again whole: the window
size, a meta-block header, each block category's type count, codes and
first count, the distance parameters and context modes, a context map,
one prefix code, a block switch, a command (its code and both extra
fields), one literal, a distance. `Compression.BrotliBitReader` reads a
64-bit buffer refilled eight bytes at a time; a read past the input
marks the step overrun and gives zeros, and the decoder then puts the
reader back where the step began and keeps the bytes it had begun on in
a carry (fewer than one step takes), so the caller's piece is let go
and the step is read again when more input comes. A literal is decoded
without that mark while 15 bits are at hand. Copies, dictionary words
(transformed into a 37-byte buffer) and uncompressed meta-blocks (taken
straight into the ring) carry on across calls by their remaining
length. Prefix codes use `Compression.HuffmanDecoding`'s two-level
tables (8 root bits), all the trees of a group end to end in one array;
the code length code is a fixed canonical code built once. Checked: the
window size pattern, reserved and padding bits (after uncompressed and
metadata headers and at the end of the stream), nibbles and metadata
lengths without needless zeros, complete codes, repeats within the
alphabet, context map runs, block types, distances (a special distance
of 0 or less), copy and insert lengths within the meta-block, and
dictionary references (length 4 to 24, transform below 121).

The static dictionary (122,784 bytes) is
`Compression.BrotliDictionaryData.inc`, checked in: it was written once
by `userland/lib/compression/make-brotli-dictionary.py`, which takes it
from the host's brotli library (libbrotlicommon's
`BrotliGetDictionary()` through ctypes) and refuses it unless its size
and CRC-32 are the RFC's (0x5136cb04); `--check` reads an include back
and checks it again. It is checked in rather than made at build time
because a build machine need not have brotli, and every host test that
compiles libhttp would otherwise need the generated file. The 121
transforms are a table written from the RFC's appendix B; the test
checks its CRC-32 (0x3d965f81) as the RFC gives it.

Zstandard: frames follow one another as one output; skippable frames
are passed over; anything else after a frame fails. The frame header
is gathered byte by byte (the window size, with the 128 MiB that zstd
itself allows by default, `MaximumWindowSize`; a dictionary id fails
with `CompressionErrorDictionaryNeeded`). A raw block is copied as its
bytes come, an RLE block written at once, a compressed block (at most
128 KiB) decoded when it is all at hand - straight from the caller's
piece when that holds all of it, else gathered first - and only once
the output before it is taken. Literals are raw (used where they are),
RLE, or Huffman coded (`Compression.ZstdHuffman`: weights direct or FSE
coded with two states, a single lookup table of up to 11 bits, one or
four streams, treeless blocks reusing the last tree);
`Compression.ZstdSequences` reads the three FSE tables (predefined,
built once per decoder; RLE; sent; repeat), then decodes each sequence
from the backward bitstream and carries it out at once: literals, then
the match from the offset (the three repeat offsets kept across the
frame's blocks). Every length, offset (against the frame's output and
the window), table and stream end is checked; so are the content size
when the header gives it and the XXH64 content checksum
(`Compression.XxHash64`) unless `VerifyChecksum` is off.

On the host (built without range checks) the decoders give roughly 250
MiB/s (brotli) and 330 MiB/s (zstd) on text at high levels, and over 1
GiB/s on repetitive data.

`make compression-test` (part of `make test`) builds the library on the
host as `tools/CompressionTest`, with vectors that
`tools/CompressionTest/make-vectors.py` makes with Python's zlib when
the test is built: zlib's output of five kinds of data at several
levels (stored, fixed only, Huffman only, run length, small windows
and small blocks, raw, zlib and gzip, several members, empty data, a
match exactly 32768 back), each decompressed whole, a byte at a time
and in varying pieces; broken streams of every kind, each refused with
its own error, whole and a byte at a time; every vector damaged forty
ways, which must be refused or decompressed but never crash (the test
is built with range checks); round trips at every level in every
format, whole and in pieces; sizes within a tenth of zlib's on the
same data; the stream adapters; gzip header fields. The samples it
compresses are then decompressed by Python's zlib and gzip
(`check-with-zlib.py`). Preset dictionaries and flushes are checked
both ways: zlib's data made with `zdict` (zlib and raw, levels 0 to 9,
a dictionary longer than the window) decompressed with the dictionary,
refused without it or with another; zlib's sync and full flushes
giving all the input before them at once, and the data after a full
flush decompressing on its own; the same of the library's own
dictionaries and flushes at every level, whose samples Python's zlib
then checks (`zdict`, decompressing up to each flush point). The brotli
and zstd decoders are checked over fixtures that
`tools/CompressionTest/make-fixtures.py` makes when the test is built,
with the host's `brotli` and `zstd` programs and Python's
`compression.zstd`: eight kinds of data (empty, one byte, text, UTF-8
in several scripts, binary records, noise, zeros, 3 MiB of repetition)
at brotli qualities 0 to 11 and windows of 2^10 and 2^24, zstd levels
1 to 22, without a checksum, a 1 KiB window, long distance matching and
streamed without a content size; several frames, skippable frames, a
metadata block (a brotli comment); streams made bit by bit (the empty
stream 06, metadata, an uncompressed meta-block, one-symbol codes,
dictionary words with and without a transform), each checked with the
host's decoder first; and broken ones: cut short, changed (brotli has no
check, so changed brotli data must only not crash), a bad window, bad
padding, trailing bytes, a bad checksum, magic or reserved bit, a
dictionary id, a 2 TiB window, a wrong content size. Each is decoded
whole, in varying pieces and a byte at a time in and out, and the
dictionary, transforms and context tables are checked against the RFC's
CRC-32s, XXH64 against known answers; the decoding speed is printed. On
the system, `gzip` (`-c`, `-d`, `-f`, `-k`, `-1` to `-9`) compresses and
decompresses files; started as `gunzip` it decompresses and as `zcat`
it decompresses to standard output (copies made by
make-system-disk.sh); coretest checks it.

## Archives (libarchive)

**libarchive** (`userland/lib/archive`, units `Archive.*`) reads zip,
tar, tar.gz, tar.zst and tar.xz files, writes zip files, extracts archives into folders
and lists an archive's folders for browsing. It is built over
libcompression (deflate, gzip, CRC-32, Zstandard, xz) and libsystem,
and its core units also build on the host. The file manager uses it for
compressed folders, pkg for packages (tar.zst).

```
  Archive.Readers     TArchiveReader (Count, Entries[], IndexOf,
                      ExtractToStream/ToFile), OpenArchive,
                      DetectArchiveFormat, IsArchiveFile
  Archive.Extraction  ExtractAll: safe names only, links last
  Archive.Folders     ListArchiveFolder: children, implied folders too
  Archive.ZipWriter   TZipWriter: AddFile/AddStream/AddFolder/AddLink, Finish
=========== formats =========================================================
  Archive.ZipReader   central directory, ZIP64, stored/deflated, CRC check
  Archive.ZipEndRecord  Archive.ZipExtraFields  Archive.ZipFormat
  Archive.TarReader   ustar, v7, GNU 'L'/'K', pax; hard links as copies
  Archive.TarFormat   Archive.RewindingStreams (tar.gz, tar.zst, seekable forward)
  Archive.XzStreams   tar.xz, decompressed into memory
  Archive.Detection   by content, not by name
=========== shared ==========================================================
  Archive.Entries (TArchiveEntry, SafeEntryPath)  Archive.Times
  Archive.Progress  Archive.Cp437  Archive.FileSystem (Sys.Files / host)
```

**Entries.** A member is a `TArchiveEntry`: its UTF-8 name with '/'
between the parts (a folder's ends with '/'), whether it is a folder or
a symbolic link (and its target), sizes, the modification time in Unix
seconds (UTC), Unix mode bits with the file type (0 when the archive
has none), whether it is encrypted, the method and the CRC-32. Zip
names are UTF-8 when flag 11 says so, else Info-ZIP's Unicode path
field when its CRC matches, else code page 437; the time is the
extended timestamp field's when there is one, else the DOS time taken
as UTC; modes come from the external attributes of members made on
Unix. Errors are `EArchiveError`; a progress callback
(`TArchiveProgressEvent`, uncompressed bytes so far) can cancel, which
raises `EArchiveCancelled`.

**Reading.** `OpenArchive` tells the format by content: a zip by a
local header at the start or its end of central directory record
(searched for backwards past a comment; data before the zip is allowed
for), gzip magic with a tar header inside, or a tar header ("ustar" or
a right checksum). The zip reader lists members from the central
directory (ZIP64 locator and extra fields included), so data
descriptors need nothing special; extraction inflates through
`TInflater` while computing the CRC-32 and refuses a wrong CRC or
size, encrypted members (flag 0 or AES) and other methods. The tar
reader walks the headers once when opened (pax `path`, `linkpath`,
`size`, `mtime`; GNU long names and links; base-256 numbers). A
.tar.gz or .tar.zst is read through `TRewindingDecoderStream`, which
decompresses forwards through libcompression's streaming decoders
(`TInflatingDecoder`, `TZstdDecoder`; several gzip members or zstd
frames read as one) and starts again only to go back, so listing and
extracting in order decompresses it once per pass. It gives the decoder
more input whenever the decoder asks, even while the decoder still
counts a byte or two among its unused input (the bits it holds): waiting
for that count to reach zero hung on a source read in small pieces. libcompression's xz
decoder works on whole buffers (it is the one the kernel unpacks RAM
disks with), so a .tar.xz is decompressed into memory when it is opened
(at most 512 MiB, `Archive.XzStreams`). A zstd file is taken for a
.tar.zst when its first block decodes to a tar header; an xz file for a
.tar.xz by its magic and, for small files, a size in its index that is a
whole number of tar blocks.

**Writing.** `TZipWriter` streams each member through `TDeflater`
(level 6) while computing its CRC-32, then writes the local header again
with the sizes (the output must be seekable); data that deflate does
not shrink is written again stored when the source can be reread. Names
get the UTF-8 flag when they are not ASCII, every member the extended
timestamp, "made by" Unix with the mode. A member expected near 4 GiB
gets a ZIP64 local header, and the central directory and end records
use ZIP64 when sizes, offsets or more than 65535 members need it, or
always with `ForceZip64`. Without `Finish` the file has no directory:
the caller deletes it.

**Extracting.** `SafeEntryPath` gives the relative path a name may be
extracted to: '\' taken as '/', '.' and empty parts dropped, and ''
for absolute names, drive letters, '..' parts and control characters.
`ExtractAll` leaves those out (and counts them), creates folders, writes
files, makes symbolic links only after every file (so nothing is written
through a link a member made), and sets folder times last. Times, modes
and links go through `Archive.FileSystem`, which calls libsystem on the
system and the host's Unix calls in the host test.

**Tests.** `make archive-test` builds the core units on the host with
range checks. `tools/ArchiveTest/make-fixtures.py` makes zip files with
Python's zipfile (stored, deflated, folders, a Unicode name, an empty
file, a link, data over 64 KiB, an extended timestamp, data
descriptors, forced ZIP64, 65540 members) and patches some by hand (a
CP437 name, the encrypted flag, a wrong CRC, unsafe names), and tar
files with tarfile (ustar, GNU, pax, tar.gz) plus an old v7 one. The
test checks every member's fields and data, extraction into folders
(modes, times, links, nothing outside), random access in a .tar.gz,
folder listing and cancelling; then writes zips (an empty file, folders,
a Unicode name, big and incompressible data, a link, a time before
1980; forced ZIP64; from files on disk; 65537 members), reads them back
and has `check-written.py` check them with Python's zipfile (testzip,
names, data, modes, DOS and extended times, ZIP64 end records).
The pax fixture is also read as .tar.zst (two Zstandard frames) and
.tar.xz. 7z is not read (TODO.md).

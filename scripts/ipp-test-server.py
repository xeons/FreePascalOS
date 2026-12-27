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
A small driverless network printer and scanner for the print service's
tests (make usb-u3-driver-test, the printing section): IPP Everywhere
over HTTP (RFC 8010/8011) and eSCL, on 127.0.0.1 (the guest reaches it
as 10.0.2.2 through QEMU's user network).

  /ipp/print   takes application/pdf and image/pwg-raster
  /ipp/urf     takes image/urf only (so a document is rendered as URF)
  /eSCL/...    a flatbed scanner whose pages are a small JPEG

The same printer and scanner answer over TLS (ipps://, https://) on a
second port, with a self-signed certificate made by openssl at start
(its SHA-256 fingerprint in PORT-FILE.tls with the port, as
"PORT sha256:HEX"). A DNS-SD responder on UDP (PORT-FILE.dnssd) answers
unicast queries as a printer's mDNS responder would: _ipp._tcp and
_ipps._tcp printers, _uscan._tcp and _uscans._tcp scanners, all at
10.0.2.2; the scanners' answers leave out the host's address, which
the browser then asks for.

Every job is written to the log (one JSON line: the path, the
operation, the document format, its size, its first bytes, whether it
came over TLS); the test reads it.

  ipp-test-server.py PORT-FILE LOG-FILE
writes the port it listens on into PORT-FILE.
"""

import base64
import http.server
import json
import hashlib
import os
import socket
import socketserver
import ssl
import struct
import subprocess
import sys
import tempfile
import threading

SCANNED_PAGE = base64.b64decode('/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAwAEADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDvdQvruHULaysbSCeSaKSUmacxBQhQdkbJPmD06U3z9e/6Bum/+DCT/wCM0XH/ACNVh/15XP8A6HBXLeJfEOrWOvXNta3flwpt2r5aHGVBPJHqamc1FXZvh8PKvLlidT5+vf8AQN03/wAGEn/xmjz9e/6Bum/+DCT/AOM1wX/CW67/AM/3/kFP/iataX4n1q41WzgmvN0ck6Iw8pBkFgD2rNVos6pZZVSvdfj/AJHZ+fr3/QN03/wYSf8Axmjz9e/6Bum/+DCT/wCM1p0VsecZnn69/wBA3Tf/AAYSf/Gadp99dzahc2V9aQQSQxRygwzmUMHLjui4I8s+vWtGsy3/AORqv/8Arytv/Q56AC4/5Gqw/wCvK5/9DgrA1/wnqGp6zcXkE1sscm3AdmB4UDsD6Vv3H/I1WH/Xlc/+hwVJLrWlQXEtvcajawzREK6SyhCMgEdeowRyKTp8+ljajXlRlzQOL/4QXVf+fiz/AO+2/wDias6d4M1K11K1uZJ7QpDMjsFdskAg8fLXdUVn7GJ0PMa7VnYKKKK1OEKzLf8A5Gq//wCvK2/9DnrTrMt/+Rqv/wDrytv/AEOegAuP+RqsP+vK5/8AQ4K06ztQsbubULa9sbuCCSGKSIiaAyhg5Q9nXBHlj1603yNe/wCglpv/AIL5P/j1AA3h/RyyPHp8NvIh3LJbDyHHBH3kwcYJ4zTv7LePi11PUIE6lfMWXJ9cyqzfhnHt1pvka9/0EtN/8F8n/wAeo8jXv+glpv8A4L5P/j1X7SXVhYI4tbgjXdd2N4UABVoGhMnuWDMAe/C+3HYF9qkcjJcaM0gwCr2lyjjvkHfsIPToD1o8jXv+glpv/gvk/wDj1Hka9/0EtN/8F8n/AMeo5+6/r5AOGs2odEmivIXZ1jxJayBVdiFALhdvUgZBI9DTbf8A5Gq//wCvK2/9Dno8jXv+glpv/gvk/wDj1O0+xu4dQub2+u4J5Joo4gIYDEFCFz3dsk+YfTpUu3QD/9k=')

CAPABILITIES = '''<?xml version="1.0" encoding="UTF-8"?>
<scan:ScannerCapabilities xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">
<pwg:Version>2.63</pwg:Version><pwg:MakeAndModel>Test Network Scanner</pwg:MakeAndModel>
<scan:Platen><scan:PlatenInputCaps><scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>3300</scan:MaxHeight>
<scan:SettingProfiles><scan:SettingProfile><scan:ColorModes><scan:ColorMode>RGB24</scan:ColorMode></scan:ColorModes>
<scan:DocumentFormats><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat></scan:DocumentFormats>
<scan:SupportedResolutions><scan:DiscreteResolutions><scan:DiscreteResolution><scan:XResolution>200</scan:XResolution>
<scan:YResolution>200</scan:YResolution></scan:DiscreteResolution></scan:DiscreteResolutions></scan:SupportedResolutions>
</scan:SettingProfile></scan:SettingProfiles></scan:PlatenInputCaps></scan:Platen></scan:ScannerCapabilities>
'''


def attribute(tag, name, value):
    if isinstance(value, int) and tag in (0x21, 0x23):
        value = struct.pack('>i', value)
    elif isinstance(value, str):
        value = value.encode()
    return bytes([tag]) + struct.pack('>H', len(name)) + name.encode() + struct.pack('>H', len(value)) + value


def values(tag, name, items):
    out = attribute(tag, name, items[0])
    for item in items[1:]:
        out += attribute(tag, '', item)
    return out


def parse_request(body):
    """The operation, request id, attributes (name: [values]) and the document."""
    operation, request_id = struct.unpack('>HI', body[2:8])
    attributes = {}
    offset = 8
    name = ''
    while offset < len(body):
        tag = body[offset]
        offset += 1
        if tag == 0x03:
            break
        if tag < 0x10:
            continue
        (length,) = struct.unpack('>H', body[offset:offset + 2])
        offset += 2
        if length:
            name = body[offset:offset + length].decode('utf-8', 'replace')
        offset += length
        (length,) = struct.unpack('>H', body[offset:offset + 2])
        offset += 2
        attributes.setdefault(name, []).append(body[offset:offset + length])
        offset += length
    return operation, request_id, attributes, body[offset:]


class State:
    lock = threading.Lock()
    jobs = 0
    scan_jobs = 0
    pages_left = {}
    log = None


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *arguments):
        pass

    def answer(self, status, content_type=None, body=b'', location=None):
        self.send_response(status)
        if content_type:
            self.send_header('Content-Type', content_type)
        if location:
            self.send_header('Location', location)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        if 'chunked' in self.headers.get('Transfer-Encoding', ''):
            data = b''
            while True:
                size = int(self.rfile.readline().split(b';')[0], 16)
                if size == 0:
                    self.rfile.readline()
                    return data
                data += self.rfile.read(size)
                self.rfile.readline()
        return self.rfile.read(int(self.headers.get('Content-Length', '0')))

    def do_POST(self):
        body = self.body()
        if self.path.startswith('/ipp/'):
            return self.ipp(body)
        if self.path == '/eSCL/ScanJobs':
            with State.lock:
                State.scan_jobs += 1
                job = State.scan_jobs
                State.pages_left[job] = 1
            self.record({'escl': 'ScanJobs', 'settings': body.decode('utf-8', 'replace')})
            scheme = 'https' if isinstance(self.connection, ssl.SSLSocket) else 'http'
            return self.answer(201, location='%s://10.0.2.2:%d/eSCL/ScanJobs/%d' %
                               (scheme, self.server.server_port, job))
        self.answer(404)

    def do_GET(self):
        if self.path == '/eSCL/ScannerCapabilities':
            return self.answer(200, 'text/xml', CAPABILITIES.encode())
        if self.path.startswith('/eSCL/ScanJobs/') and self.path.endswith('/NextDocument'):
            job = int(self.path.split('/')[3])
            with State.lock:
                left = State.pages_left.get(job, 0)
                State.pages_left[job] = max(0, left - 1)
            if left > 0:
                self.record({'escl': 'NextDocument', 'job': job})
                return self.answer(200, 'image/jpeg', SCANNED_PAGE)
        self.answer(404)

    def do_DELETE(self):
        self.answer(200)

    def record(self, entry):
        entry['tls'] = isinstance(self.connection, ssl.SSLSocket)
        with State.lock:
            State.log.write(json.dumps(entry) + '\n')
            State.log.flush()

    def ipp(self, body):
        operation, request_id, attributes, document = parse_request(body)
        formats = ['image/urf'] if self.path == '/ipp/urf' else ['application/pdf', 'image/pwg-raster']
        out = struct.pack('>BBHI', 2, 0, 0, request_id) + b'\x01'
        out += attribute(0x47, 'attributes-charset', 'utf-8') + attribute(0x48, 'attributes-natural-language', 'en')
        if operation == 0x000B:
            out += b'\x04'
            out += attribute(0x45, 'printer-uri-supported', 'ipp://10.0.2.2:%d%s' % (self.server.server_port, self.path))
            out += attribute(0x41, 'printer-make-and-model', 'Test Network Printer')
            out += attribute(0x23, 'printer-state', 3)
            out += values(0x49, 'document-format-supported', formats)
            out += attribute(0x44, 'media-default', 'na_letter_8.5x11in')
            out += values(0x44, 'urf-supported', ['V1.4', 'W8', 'RS100'])
            out += attribute(0x32, 'pwg-raster-document-resolution-supported', struct.pack('>iiB', 100, 100, 3))
            out += values(0x44, 'pwg-raster-document-type-supported', ['sgray_8'])
        elif operation == 0x0002:
            document_format = attributes.get('document-format', [b''])[0].decode()
            with State.lock:
                State.jobs += 1
                job = State.jobs
            self.record({'path': self.path, 'operation': 'Print-Job', 'job': job, 'format': document_format,
                         'size': len(document), 'start': document[:8].hex(),
                         'user': attributes.get('requesting-user-name', [b''])[0].decode(),
                         'name': attributes.get('job-name', [b''])[0].decode()})
            accepted = document_format in formats
            if not accepted:
                out = struct.pack('>BBHI', 2, 0, 0x040A, request_id) + out[8:]
            out += b'\x02' + attribute(0x21, 'job-id', job) + attribute(0x23, 'job-state', 9 if accepted else 8)
        elif operation == 0x0009:
            out += b'\x02' + attribute(0x23, 'job-state', 9)
        out += b'\x03'
        self.answer(200, 'application/ipp', out)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def dns_name(name):
    out = b''
    for label in name.split('.'):
        out += bytes([len(label)]) + label.encode()
    return out + b'\0'


def dns_record(name, kind, data, cache_flush=True):
    return dns_name(name) + struct.pack('>HHIH', kind, 0x8001 if cache_flush else 1, 120, len(data)) + data


def read_question_names(data):
    count = struct.unpack('>H', data[4:6])[0]
    position = 12
    questions = []
    for _ in range(count):
        labels = []
        while data[position]:
            length = data[position]
            labels.append(data[position + 1:position + 1 + length].decode('utf-8', 'replace'))
            position += 1 + length
        kind = struct.unpack('>H', data[position + 1:position + 3])[0]
        position += 5
        questions.append(('.'.join(labels), kind))
    return questions


def dnssd_services(http_port, tls_port):
    """(service type, instance label, port, TXT strings, address given)."""
    return [('_ipp._tcp.local', 'FreePascalOS Test Printer', http_port,
             ['txtvers=1', 'rp=ipp/print', 'ty=FreePascalOS Test Printer', 'pdl=application/pdf'], True),
            ('_ipps._tcp.local', 'FreePascalOS Secure Printer', tls_port,
             ['txtvers=1', 'rp=ipp/print', 'ty=FreePascalOS Test Printer'], True),
            ('_uscan._tcp.local', 'FreePascalOS Test Scanner', http_port,
             ['txtvers=1', 'rs=eSCL', 'ty=FreePascalOS Virtual Scanner'], False),
            ('_uscans._tcp.local', 'FreePascalOS Secure Scanner', tls_port,
             ['txtvers=1', 'rs=eSCL', 'ty=FreePascalOS Virtual Scanner'], False)]


def dnssd_answer(query, http_port, tls_port):
    host = 'fpos-test-printer.local'
    address = bytes([10, 0, 2, 2])
    answers = []
    for name, kind in read_question_names(query):
        for service, label, port, texts, with_address in dnssd_services(http_port, tls_port):
            instance = label + '.' + service
            srv = struct.pack('>HHH', 0, 0, port) + dns_name(host)
            txt = b''.join(bytes([len(text)]) + text.encode() for text in texts)
            if kind == 12 and name.lower() == service:
                answers.append(dns_record(service, 12, dns_name(instance), False))
                answers.append(dns_record(instance, 33, srv))
                answers.append(dns_record(instance, 16, txt))
                if with_address:
                    answers.append(dns_record(host, 1, address))
            elif kind == 33 and name.lower() == instance.lower():
                answers.append(dns_record(instance, 33, srv))
            elif kind == 16 and name.lower() == instance.lower():
                answers.append(dns_record(instance, 16, txt))
        if kind == 1 and name.lower() == host:
            answers.append(dns_record(host, 1, address))
    if not answers:
        return None
    return struct.pack('>HHHHHH', struct.unpack('>H', query[0:2])[0], 0x8400, 0, len(answers), 0, 0) + b''.join(answers)


def serve_dnssd(sock, http_port, tls_port):
    while True:
        query, sender = sock.recvfrom(9000)
        try:
            questions = read_question_names(query)
            response = dnssd_answer(query, http_port, tls_port)
        except (IndexError, struct.error):
            continue
        with State.lock:
            State.log.write(json.dumps({'dnssd': [name for name, kind in questions],
                                        'kinds': [kind for name, kind in questions]}) + '\n')
            State.log.flush()
        if response:
            sock.sendto(response, sender)


def make_certificate(directory):
    key = os.path.join(directory, 'key.pem')
    certificate = os.path.join(directory, 'certificate.pem')
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                    '-nodes', '-keyout', key, '-out', certificate, '-days', '30', '-subj', '/CN=fpos-test-printer',
                    '-addext', 'subjectAltName=IP:10.0.2.2'],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return key, certificate


def main():
    State.log = open(sys.argv[2], 'w')
    server = Server(('127.0.0.1', 0), Handler)
    directory = tempfile.mkdtemp(prefix='ipp-test-server-')
    key, certificate = make_certificate(directory)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    secure = Server(('127.0.0.1', 0), Handler)
    secure.socket = context.wrap_socket(secure.socket, server_side=True)
    der = ssl.PEM_cert_to_DER_cert(open(certificate).read())
    dnssd = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dnssd.bind(('127.0.0.1', 0))
    threading.Thread(target=secure.serve_forever, daemon=True).start()
    threading.Thread(target=serve_dnssd, args=(dnssd, server.server_port, secure.server_port), daemon=True).start()
    with open(sys.argv[1] + '.tls', 'w') as port_file:
        port_file.write('%d sha256:%s' % (secure.server_port, hashlib.sha256(der).hexdigest()))
    with open(sys.argv[1] + '.dnssd', 'w') as port_file:
        port_file.write(str(dnssd.getsockname()[1]))
    # Last: the test waits for this one.
    with open(sys.argv[1], 'w') as port_file:
        port_file.write(str(server.server_port))
    server.serve_forever()


if __name__ == '__main__':
    main()

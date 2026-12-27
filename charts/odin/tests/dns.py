"""A name server for the test of the entry: the name is unknown until the file named by the second argument exists."""
import os, socket, sys

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
while True:
    q, who = s.recvfrom(512)
    end = q.index(b"\0", 12) + 5
    question = q[12:end]
    kind = question[-4:-2]
    found = os.path.exists(sys.argv[2])
    address = found and kind == b"\0\1"
    head = q[:2] + (b"\x81\x80" if found else b"\x81\x83") + b"\0\1" + (b"\0\1" if address else b"\0\0") + b"\0\0\0\0"
    answer = b"\xc0\x0c\0\1\0\1\0\0\0\1\0\4\x7f\0\0\1" if address else b""
    s.sendto(head + question + answer, who)

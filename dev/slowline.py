# A bad line between two copies of the game on one PC: python3 slowline.py <port to join> <host's port> [delay ms] [jitter ms] [loss %] [KB/s to a guest]
import heapq, random, select, socket, sys, time
listen, host = int(sys.argv[1]), int(sys.argv[2])
delay, jitter, loss, rate = [float(a) for a in (sys.argv[3:] + ["50", "25", "1", "512"][len(sys.argv) - 3:])]
front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
front.bind(("127.0.0.1", listen))
back, free_at, queue, n = {}, {}, [], 0
while True:
    wait = max(0.0, queue[0][0] - time.monotonic()) if queue else 0.5
    for s in select.select([front, *back.values()], [], [], min(wait, 0.5))[0]:
        try:
            data, at = s.recvfrom(65535)
        except OSError:
            continue
        if s is front:
            if at not in back:
                back[at] = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                back[at].connect(("127.0.0.1", host))
            out, to = back[at], None
        else:
            out, to = front, next(k for k, v in back.items() if v is s)
        if random.random() * 100 < loss:
            continue
        start = now = time.monotonic()
        if to:
            start = max(now, free_at.get(to, 0))
            free_at[to] = start + len(data) / (rate * 1024)
            start = free_at[to]
        n += 1
        heapq.heappush(queue, (start + (delay + random.random() * jitter) / 1000, n, out, to, data))
    while queue and queue[0][0] <= time.monotonic():
        _, _, out, to, data = heapq.heappop(queue)
        try:
            out.sendto(data, to) if to else out.send(data)
        except OSError:
            pass

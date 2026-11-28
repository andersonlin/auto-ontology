"""Count PostgreSQL TCP payload forwarded by the dedicated benchmark proxy."""
import asyncio
import json

totals = {"client_to_polar": 0, "polar_to_client": 0}


async def relay(reader, writer, direction):
    while data := await reader.read(65536):
        totals[direction] += len(data)
        writer.write(data)
        await writer.drain()


async def postgres(client, output):
    upstream = None
    try:
        source, upstream = await asyncio.open_connection("host.docker.internal", 5436)
        tasks = [
            asyncio.create_task(relay(client, upstream, "client_to_polar")),
            asyncio.create_task(relay(source, output, "polar_to_client")),
        ]
        _, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
    finally:
        output.close()
        if upstream:
            upstream.close()


async def metrics(reader, writer):
    await reader.readuntil(b"\r\n\r\n")
    body = json.dumps(totals).encode()
    writer.write(b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: "
                 + str(len(body)).encode() + b"\r\n\r\n" + body)
    await writer.drain()
    writer.close()


async def main():
    pg = await asyncio.start_server(postgres, "0.0.0.0", 5546)
    stats = await asyncio.start_server(metrics, "0.0.0.0", 8999)
    async with pg, stats:
        await asyncio.gather(pg.serve_forever(), stats.serve_forever())


asyncio.run(main())

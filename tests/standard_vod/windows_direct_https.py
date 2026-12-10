"""Basic DNS/TCP/TLS diagnosis after an anonymous direct V transport failure."""
import socket
import ssl


for host in ('www.nicovideo.jp', 'nvapi.nicovideo.jp', 'delivery.domand.nicovideo.jp'):
    try:
        socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    except socket.gaierror as error:
        print(f'{host} DNS failed [{error.errno}]', flush=True)
        continue
    try:
        with socket.create_connection((host, 443), timeout=5) as connection:
            try:
                with ssl.create_default_context().wrap_socket(connection, server_hostname=host):
                    print(f'{host} direct DNS/TCP/TLS succeeded', flush=True)
            except (ssl.SSLError, OSError) as error:
                print(f'{host} TLS failed [{type(error).__name__}/{error.errno}]', flush=True)
    except OSError as error:
        print(f'{host} TCP failed [{type(error).__name__}/{error.errno}]', flush=True)

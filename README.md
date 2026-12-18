# rpc-protocol-grpc

gRPC **binding** for [`rpc-protocol`](https://github.com/egao1980/rpc-protocol): an `rpc-transport` over [`grpc-protocol`](https://github.com/egao1980/grpc-protocol).

Wire backends stay where they are (`grpc-backend-http2`, `grpc-backend-native`). This repo only maps interaction modes.

| Mode | rpc-protocol | gRPC |
|------|--------------|------|
| `:call-response` | `rpc-call` | unary |
| `:notify` | `rpc-notify` | unary, reply dropped |
| `:call-stream` | `rpc-call-stream` | server stream |
| `:client-stream` | `rpc-client-stream` | client stream |
| `:bidi-stream` | `rpc-bidi-stream` | bidi (`grpc-backend-http2` **0.2.0+** flush-on-first-recv) |

```lisp
(asdf:load-system "grpc-backend-http2")   ; or grpc-backend-native
(asdf:load-system "rpc-protocol-grpc")

(let ((tr (rpc-protocol-grpc:grpc-rpc-connect "localhost:50051"
                                              :credentials :insecure)))
  (unwind-protect
       (rpc-protocol:rpc-invoke "/pkg.Svc/Ping" request :transport tr)
    (rpc-protocol:rpc-close tr)))
```

Serve (unary, TLS via the loaded gRPC backend):

```lisp
(let ((tr (rpc-protocol-grpc:grpc-rpc-listen
           :host "127.0.0.1" :port 8443
           :credentials (list :ssl :cert #p"cert.pem" :key #p"key.pem"))))
  (rpc-protocol:rpc-serve
   (lambda (method params)
     (declare (ignore method))
     params)
   :transport tr))
```

`rpc-serve` returns two values: a function that stops the server, and the
`grpc-protocol:grpc-server` (port 0 → `grpc-server-port` is the bound one).

Who is calling (**0.3.0**, needs grpc-protocol 0.3.0 and a backend that fills
call metadata, e.g. grpc-backend-http2 0.6.0): `:authenticate` is a function of
the incoming call (a `grpc-protocol:grpc-accept-stream`) → principal or NIL.
Called once per call in the handler's thread; the handler runs with
`rpc-protocol:*rpc-principal*` bound to it. NIL or no `:authenticate` =
anonymous (no refusal); without it the special is always NIL.

```lisp
(rpc-protocol:rpc-serve
 (lambda (method params)
   (declare (ignore method params))
   rpc-protocol:*rpc-principal*)
 :transport tr
 :authenticate (lambda (call)
                 (lookup-token
                  (grpc-protocol:grpc-metadata-value
                   (grpc-protocol:grpc-accept-stream-metadata call)
                   "authorization"))))
```

Clients send credentials as channel metadata:
`(grpc-rpc-connect target :metadata '(:authorization "Bearer t"))`.

JSON-RPC is a different repo: [`rpc-protocol-json`](https://github.com/egao1980/rpc-protocol-json).

## License

MIT

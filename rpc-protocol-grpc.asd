(defsystem "rpc-protocol-grpc"
  :version "0.3.0"
  :description "gRPC binding for rpc-protocol (unary + streams + serve over grpc-protocol)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "rpc-protocol" "0.3.0") (:version "grpc-protocol" "0.3.0"))
  :properties (:cl-repo (:ci (:with ("dissect" "http-server-backend-http2" "http2"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "backend"))
  :in-order-to ((test-op (test-op "rpc-protocol-grpc/tests"))))

(defsystem "rpc-protocol-grpc/tests"
  :depends-on ("rpc-protocol-grpc" (:version "rove" "0.15.1")
               (:version "rove-fixtures" "0.1.2")
               (:version "grpc-backend-http2" "0.6.0")
               "http-protocol" (:version "http-backend-async" "0.9.0") "event-backend-libuv"
               "http-backend-async/http2"
               "http2/server/threaded"
               "encoding-protocol" "concurrency-protocol")
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "backend-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))

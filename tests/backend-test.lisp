(in-package #:rpc-protocol-grpc/tests)

(defclass mock-backend (grpc-protocol:grpc-backend) ())

(defclass mock-channel (grpc-protocol:grpc-channel) ())

(defclass mock-stream (grpc-protocol:grpc-stream)
  ((inbox :initarg :inbox :initform nil :accessor mock-inbox)
   (outbox :initform nil :accessor mock-outbox)))

(defmethod grpc-protocol:backend-grpc-connect ((backend mock-backend) target
                                               &key credentials metadata)
  (make-instance 'mock-channel
                 :target target
                 :backend backend
                 :credentials credentials
                 :metadata metadata))

(defmethod grpc-protocol:backend-grpc-call ((channel mock-channel) method request
                                            &key timeout metadata)
  (declare (ignore timeout metadata))
  (list :ok method request (grpc-protocol:grpc-channel-target channel)))

(defmethod grpc-protocol:backend-grpc-stream ((channel mock-channel) method
                                              &key metadata)
  (make-instance 'mock-stream
                 :channel channel
                 :method method
                 :inbox (copy-list (getf metadata :inbox))))

(defmethod grpc-protocol:grpc-send ((stream mock-stream) message &key)
  (push message (mock-outbox stream))
  message)

(defmethod grpc-protocol:grpc-recv ((stream mock-stream) &key timeout)
  (declare (ignore timeout))
  (or (pop (mock-inbox stream)) :eof))

(defun with-mock (fn)
  (let ((grpc-protocol:*grpc-backend* (make-instance 'mock-backend)))
    (funcall fn)))

(deftest connect-call-response
  (with-mock
    (lambda ()
      (let ((tr (rpc-protocol-grpc:grpc-rpc-connect "localhost:1"
                                                    :credentials :insecure)))
        (ok (typep tr 'rpc-protocol:rpc-transport))
        (ok (typep (rpc-protocol-grpc:grpc-rpc-channel tr)
                   'grpc-protocol:grpc-channel))
        (rpc-protocol-grpc:use-grpc-rpc-transport tr)
        (ok (equalp (list :ok "/pkg.Svc/Ping" #(1 2) "localhost:1")
                    (rpc-protocol:rpc-invoke "/pkg.Svc/Ping" #(1 2)
                                             :mode :call-response)))
        (ok (eq t (rpc-protocol:rpc-invoke "/pkg.Svc/Ping" #(9)
                                           :mode :notify)))
        (rpc-protocol:rpc-close tr)
        (ok (grpc-protocol:grpc-channel-closed-p
             (rpc-protocol-grpc:grpc-rpc-channel tr)))))))

(deftest call-stream
  (with-mock
    (lambda ()
      (let* ((tr (rpc-protocol-grpc:grpc-rpc-connect "localhost:1"))
             (s (rpc-protocol:rpc-call-stream "/pkg.Svc/Watch" 'req
                                              :transport tr
                                              :metadata '(:inbox (a b)))))
        (ok (eq :call-stream (rpc-protocol:rpc-stream-mode s)))
        (ok (equal '(req) (mock-outbox (rpc-protocol-grpc:grpc-rpc-stream-inner s))))
        (ok (eq 'a (rpc-protocol:rpc-recv s)))
        (ok (eq 'b (rpc-protocol:rpc-recv s)))
        (ok (eq :eof (rpc-protocol:rpc-recv s)))
        (rpc-protocol:rpc-close s)
        (ok (rpc-protocol:rpc-stream-closed-p s))))))

(deftest client-and-bidi
  (with-mock
    (lambda ()
      (let ((tr (rpc-protocol-grpc:grpc-rpc-connect "localhost:1")))
        (let ((s (rpc-protocol:rpc-invoke "/pkg.Svc/Upload" nil
                                          :mode :client-stream
                                          :transport tr)))
          (ok (eq :client-stream (rpc-protocol:rpc-stream-mode s)))
          (ok (eq 'chunk (rpc-protocol:rpc-send s 'chunk)))
          (rpc-protocol:rpc-close s))
        (let ((s (rpc-protocol:rpc-invoke "/pkg.Svc/Chat" nil
                                          :mode :bidi-stream
                                          :transport tr
                                          :metadata '(:inbox (hi)))))
          (ok (eq :bidi-stream (rpc-protocol:rpc-stream-mode s)))
          (ok (eq 'hi (rpc-protocol:rpc-recv s)))
          (ok (eq 'yo (rpc-protocol:rpc-send s 'yo)))
          (rpc-protocol:rpc-close s))))))

(defclass mock-server (grpc-protocol:grpc-server)
  ((handlers :initarg :handlers :accessor mock-server-handlers)))

(defmethod grpc-protocol:backend-grpc-serve ((backend mock-backend) handlers
                                             &key host port credentials metadata)
  (declare (ignore metadata))
  (let ((s (make-instance 'mock-server
                          :backend backend
                          :host (or host "127.0.0.1")
                          :port (or port 0)
                          :credentials credentials
                          :handlers handlers)))
    (setf (grpc-protocol:grpc-server-running-p s) t)
    s))

(deftest serve-starts-and-stops
  (with-mock
    (lambda ()
      (let* ((tr (rpc-protocol-grpc:grpc-rpc-listen
                  :host "127.0.0.1" :port 8443
                  :credentials '(:ssl :cert "c" :key "k")))
             (stop (rpc-protocol:rpc-serve
                    (lambda (method params)
                      (declare (ignore method))
                      params)
                    :transport tr)))
        (ok (functionp stop))
        (funcall stop)))))

(deftest listen-target
  (with-mock
    (lambda ()
      (let ((tr (rpc-protocol-grpc:grpc-rpc-listen
                 :host "127.0.0.1" :port 9
                 :credentials :ssl)))
        (ok (typep tr 'rpc-protocol-grpc:grpc-rpc-transport))
        (ok (equal "127.0.0.1:9"
                   (grpc-protocol:grpc-channel-target
                    (rpc-protocol-grpc:grpc-rpc-channel tr))))))))

;;; rpc-protocol-grpc#7: :authenticate binds rpc-protocol:*rpc-principal*.

(defun %bearer-principal (call)
  "Test authenticator: the token after Bearer in authorization, NIL without one."
  (let ((auth (grpc-protocol:grpc-metadata-value
               (grpc-protocol:grpc-accept-stream-metadata call) "authorization")))
    (and auth (> (length auth) 7) (subseq auth 7))))

(defun %whoami (method params)
  (declare (ignore method params))
  (or rpc-protocol:*rpc-principal* "anonymous"))

(defun %call-as (server principal)
  "Run SERVER's registered unary handler on a mock call carrying PRINCIPAL's token."
  (let ((handler (grpc-protocol:find-grpc-method-handler
                  (mock-server-handlers server) "/t.S/WhoAmI")))
    (funcall (grpc-protocol:grpc-method-handler-function handler)
             nil
             (make-instance 'grpc-protocol:grpc-accept-stream
                            :channel nil :method "/t.S/WhoAmI"
                            :metadata (and principal
                                           (list (cons "authorization"
                                                       (format nil "Bearer ~a" principal))))))))

(defvar *served* nil)

(defmethod grpc-protocol:backend-grpc-serve :around ((backend mock-backend) handlers
                                                     &key host port credentials metadata)
  (declare (ignore handlers host port credentials metadata))
  (setf *served* (call-next-method)))

(deftest authenticate-binds-principal-in-process
  (with-mock
      (lambda ()
        (let ((stop (rpc-protocol:rpc-serve #'%whoami
                                            :transport (rpc-protocol-grpc:grpc-rpc-listen
                                                        :port 1 :credentials :ssl)
                                            :authenticate #'%bearer-principal)))
          (ok (equal "alice" (%call-as *served* "alice")))
          (ok (equal "anonymous" (%call-as *served* nil)))
          (funcall stop))
        (testing "without :authenticate every caller is anonymous, token or not"
          (let ((stop (rpc-protocol:rpc-serve #'%whoami
                                              :transport (rpc-protocol-grpc:grpc-rpc-listen
                                                          :port 1 :credentials :ssl)))
                (rpc-protocol:*rpc-principal* "server-thread-value"))
            (ok (equal "anonymous" (%call-as *served* "alice")))
            (funcall stop))))))

;;; Live loopback: grpc-backend-http2 server, the stack's client
;;; (http-backend-async × libuv), three callers in flight at once.

(defvar *arrived* nil)
(defvar *release* nil)

(defun %utf-8 (string)
  (coerce (encoding-protocol:encode-to-octets string :encoding :utf-8)
          '(vector (unsigned-byte 8))))

(defun %principal-across-a-meeting (method params)
  "All callers' handlers are in flight together: each reads the principal, waits
for the test to let them go on (at most 5 s), and reads it again."
  (declare (ignore method params))
  (let ((before rpc-protocol:*rpc-principal*))
    (stack-concurrency:signal-semaphore *arrived*)
    (stack-concurrency:wait-on-semaphore *release* :timeout 5)
    (%utf-8 (format nil "~a ~a"
                    (or before "anonymous")
                    (or rpc-protocol:*rpc-principal* "anonymous")))))

(defun %tls-file (name)
  (merge-pathnames (concatenate 'string "tests/tls/" name)
                   (asdf:system-source-directory "rpc-protocol-grpc")))

(defun %loopback-http ()
  (let ((eb (event-backend-libuv:make-libuv-backend)))
    (setf http-backend-async:*event-backend-maker* (lambda () eb))
    (http-backend-async:ensure-http2)
    (http-backend-async:make-async-backend)))

(defun %live-call-as (http port principal)
  (let ((tr (rpc-protocol-grpc:grpc-rpc-connect
             (format nil "127.0.0.1:~d" port)
             :credentials :ssl
             :backend (grpc-backend-http2:make-http2-grpc-backend)
             :metadata (list* :http-backend http
                              :http-client (http-protocol:make-http-client
                                            http :http-version :http/2 :verify nil)
                              (and principal
                                   (list :authorization (format nil "Bearer ~a" principal)))))))
    (unwind-protect
         (encoding-protocol:decode
          (rpc-protocol:rpc-call "/t.S/WhoAmI" (%utf-8 "?") :transport tr :timeout 15)
          :encoding :utf-8)
      (rpc-protocol:rpc-close tr))))

(deftest live-concurrent-callers-see-their-own-principal
  (setf *arrived* (stack-concurrency:make-semaphore)
        *release* (stack-concurrency:make-semaphore))
  (let* ((http (%loopback-http))
         (backend (grpc-backend-http2:make-http2-grpc-backend))
         (stop nil)
         (port nil))
    ;; Through rpc-serve: its options reach this backend (rpc-protocol 0.3.0).
    (multiple-value-bind (stop-fn server)
        (rpc-protocol:rpc-serve
         #'%principal-across-a-meeting
         :transport (rpc-protocol-grpc:grpc-rpc-listen
                     :port 0 :backend backend
                     :credentials (list :ssl :cert (%tls-file "cert.pem")
                                        :key (%tls-file "key.pem")))
         :authenticate #'%bearer-principal)
      (setf stop stop-fn
            port (grpc-protocol:grpc-server-port server)))
    (unwind-protect
         (let ((callers (loop for who in '("alice" "bob" nil)
                              collect (let ((who who))
                                        (stack-concurrency:make-thread
                                         (lambda () (%live-call-as http port who))
                                         :name "grpc-principal caller")))))
           (ok (loop repeat 3
                     always (stack-concurrency:wait-on-semaphore *arrived* :timeout 10))
               "three handlers in flight at once")
           (stack-concurrency:signal-semaphore *release* :count 3)
           (let ((answers (mapcar (lambda (th) (stack-concurrency:join-thread th :timeout 20))
                                  callers)))
             (ok (equal "alice alice" (first answers)))
             (ok (equal "bob bob" (second answers)))
             (ok (equal "anonymous anonymous" (third answers)))))
      (stack-concurrency:signal-semaphore *release* :count 3)
      (funcall stop))))

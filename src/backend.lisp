(in-package #:rpc-protocol-grpc)

;;; rpc-protocol interaction modes over grpc-protocol.
;;; Wire backends (http2 / native) stay on grpc-protocol; this is the adapter.

(defclass grpc-rpc-transport (rpc-protocol:rpc-transport)
  ((channel :initarg :channel :reader grpc-rpc-channel))
  (:documentation "rpc-transport wrapping a grpc-protocol channel."))

(defclass grpc-rpc-stream (rpc-protocol:rpc-stream)
  ((grpc-stream :initarg :grpc-stream :reader grpc-rpc-stream-inner)))

(defun grpc-rpc-connect (target &key credentials metadata
                         (backend grpc-protocol:*grpc-backend*))
  "Open a gRPC channel and return it as an rpc-transport."
  (make-instance 'grpc-rpc-transport
                 :channel (grpc-protocol:grpc-connect
                           target
                           :credentials credentials
                           :metadata metadata
                           :backend backend)))

(defun use-grpc-rpc-transport (transport)
  (setf rpc-protocol:*rpc-transport* transport)
  transport)

(defmethod rpc-protocol:backend-rpc-call ((transport grpc-rpc-transport) method params
                                          &key timeout id)
  (declare (ignore id))
  (handler-case
      (grpc-protocol:grpc-call (grpc-rpc-channel transport) method params
                               :timeout timeout)
    (grpc-protocol:grpc-error (c)
      (error 'rpc-protocol:rpc-error
             :message (grpc-protocol:grpc-error-message c)
             :code rpc-protocol:+internal-error+
             :data (list :status (grpc-protocol:grpc-error-status c)
                         :details (grpc-protocol:grpc-error-details c))))))

(defmethod rpc-protocol:backend-rpc-notify ((transport grpc-rpc-transport) method params)
  ;; gRPC has no notify; unary and drop the reply.
  (rpc-protocol:backend-rpc-call transport method params)
  t)

(defun %parse-target (target)
  (let* ((s (or target ""))
         (cut (max (or (search "://" s) -3) 0))
         (hostport (if (plusp cut) (subseq s (+ cut 3)) s))
         (hostport (string-right-trim "/" hostport))
         (colon (position #\: hostport :from-end t)))
    (if (and colon (every #'digit-char-p (subseq hostport (1+ colon))))
        (values (subseq hostport 0 colon)
                (parse-integer (subseq hostport (1+ colon))))
        (values hostport nil))))

(defun grpc-rpc-listen (&key (host "127.0.0.1") port credentials metadata
                         (backend grpc-protocol:*grpc-backend*))
  "Server-side transport. Does not open a client channel."
  (make-instance 'grpc-rpc-transport
                 :channel (make-instance 'grpc-protocol:grpc-channel
                                         :target (format nil "~A:~A" host (or port 0))
                                         :backend backend
                                         :credentials credentials
                                         :metadata metadata)))

(defun %unary-handlers (handler authenticate)
  (lambda (method)
    (grpc-protocol:make-grpc-method-handler
     method
     (lambda (request stream)
       (let ((rpc-protocol:*rpc-principal*
               (and authenticate (funcall authenticate stream))))
         (funcall handler method request)))
     :kind :unary)))

(defmethod rpc-protocol:backend-rpc-serve ((transport grpc-rpc-transport) handler
                                           &key authenticate)
  "Serve HANDLER (METHOD PARAMS) as unary gRPC methods. Returns two values: a
function that stops the server, and the GRPC-PROTOCOL:GRPC-SERVER (0.3.0; its
GRPC-SERVER-PORT is the bound port when the transport's port was 0).

AUTHENTICATE (0.3.0): a function of the incoming call, a
GRPC-PROTOCOL:GRPC-ACCEPT-STREAM, to a principal or NIL. Read the caller's
credentials from its metadata, e.g.
  (grpc-protocol:grpc-metadata-value
   (grpc-protocol:grpc-accept-stream-metadata call) \"authorization\")
It is called once per call, before HANDLER, in the thread that runs HANDLER,
and HANDLER runs with RPC-PROTOCOL:*RPC-PRINCIPAL* bound to its value. NIL
(or no AUTHENTICATE) serves the call as anonymous; nothing is refused. Without
AUTHENTICATE the special is bound to NIL, so an outer value never reaches a
handler."
  (let* ((ch (grpc-rpc-channel transport))
         (meta (grpc-protocol:grpc-channel-metadata ch)))
    (multiple-value-bind (host port)
        (%parse-target (grpc-protocol:grpc-channel-target ch))
      (let ((server (grpc-protocol:grpc-serve
                     (%unary-handlers handler authenticate)
                     :host (or host "127.0.0.1")
                     :port port
                     :credentials (grpc-protocol:grpc-channel-credentials ch)
                     :metadata meta
                     :backend (or (grpc-protocol:grpc-channel-backend ch)
                                  grpc-protocol:*grpc-backend*))))
        (values (lambda ()
                  (grpc-protocol:grpc-stop server))
                server)))))

(defun %open-stream (transport method mode metadata)
  (make-instance 'grpc-rpc-stream
                 :transport transport
                 :method method
                 :mode mode
                 :grpc-stream (grpc-protocol:grpc-stream
                               (grpc-rpc-channel transport)
                               method
                               :metadata metadata)))

(defmethod rpc-protocol:backend-rpc-call-stream ((transport grpc-rpc-transport) method params
                                                 &key timeout id metadata)
  (declare (ignore timeout id))
  (let ((stream (%open-stream transport method :call-stream metadata)))
    (rpc-protocol:backend-rpc-send stream params)
    stream))

(defmethod rpc-protocol:backend-rpc-client-stream ((transport grpc-rpc-transport) method
                                                   &key timeout id metadata)
  (declare (ignore timeout id))
  (%open-stream transport method :client-stream metadata))

(defmethod rpc-protocol:backend-rpc-bidi-stream ((transport grpc-rpc-transport) method
                                                 &key timeout id metadata)
  (declare (ignore timeout id))
  (%open-stream transport method :bidi-stream metadata))

(defmethod rpc-protocol:backend-rpc-send ((stream grpc-rpc-stream) message &key)
  (grpc-protocol:grpc-send (grpc-rpc-stream-inner stream) message))

(defmethod rpc-protocol:backend-rpc-recv ((stream grpc-rpc-stream) &key timeout)
  (grpc-protocol:grpc-recv (grpc-rpc-stream-inner stream) :timeout timeout))

(defmethod rpc-protocol:backend-rpc-close ((stream grpc-rpc-stream) &key)
  (grpc-protocol:grpc-close (grpc-rpc-stream-inner stream))
  (setf (rpc-protocol:rpc-stream-closed-p stream) t)
  stream)

(defmethod rpc-protocol:backend-rpc-close ((transport grpc-rpc-transport) &key)
  (grpc-protocol:grpc-close (grpc-rpc-channel transport))
  transport)

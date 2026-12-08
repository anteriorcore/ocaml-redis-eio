type t

type endpoint = {host: string; port: int}

val create :
     sw:Eio.Switch.t
  -> net:[> 'tag Eio.Net.ty] Eio.Net.t
  -> ?pool_size:int
  -> ?authenticator:X509.Authenticator.t
  -> string
  -> (t, Error.t) result

val seed : t -> endpoint

val execute :
  t -> endpoint -> ?asking:bool -> string list -> (Resp.t, Error.t) result

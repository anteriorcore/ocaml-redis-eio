open Redis_eio_private

type t

type address = {host: string; port: int}

type config

val config_of_url :
     sw:Eio.Switch.t
  -> net:[> 'tag Eio.Net.ty] Eio.Net.t
  -> ?pool_size:int
  -> ?authenticator:X509.Authenticator.t
  -> string
  -> (config * address, Error.t) result

val create : config -> address -> t

val address : t -> address

val execute : t -> ?asking:bool -> string list -> (Resp.t, Error.t) result

open Redis_eio_private

type t

type factory

val make_factory :
     sw:Eio.Switch.t
  -> net:[> 'tag Eio.Net.ty] Eio.Net.t
  -> pool_size:int
  -> authenticator:X509.Authenticator.t option
  -> tls:bool
  -> (factory, Error.t) result

val create : factory -> Address.t -> t

val address : t -> Address.t

val disconnect : t -> unit

val execute : t -> ?asking:bool -> string list -> (Resp.t, Error.t) result

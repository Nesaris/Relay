// Caddy, ses modules standard et le module DNS Cloudflare, compilés ici avec
// leurs dépendances aux versions corrigées (voir le Dockerfile).
package main

import (
	caddycmd "github.com/caddyserver/caddy/v2/cmd"

	_ "github.com/caddy-dns/cloudflare"
	_ "github.com/caddyserver/caddy/v2/modules/standard"
)

func main() {
	caddycmd.Main()
}

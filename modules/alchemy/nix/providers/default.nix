# Default Alchemy v2 provider & adapter modules.
#
# Each file under `./providers/` is authored as a standalone Nix module using
# the exact same `stackpanel.alchemy.{providers,adapters}` contract a third-party
# publisher uses, imported here as bundled defaults.
{ ... }:
{
  imports = [
    ./aws.nix
    ./aws-ec2.nix
    ./cloudflare.nix
    ./docker.nix
    ./github.nix
    ./neon.nix
    ./upstash.nix
  ];
}

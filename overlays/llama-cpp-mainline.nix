# Mainline llama.cpp (github:ggml-org/llama.cpp, pinned in flake.nix) for
# models the PrismML fork predates: Qwen4 (ggml-org/llama.cpp#33626, merged
# 2026-12-03). Same build as overlays/llama-cpp-prism.nix: upstream's
# .devops/nix package against a CUDA nixpkgs pinned to the RTX 4090's sm_89.
# The web UI is not embedded in the server (llama-swap fronts it). Upstream's
# package names CUDA's cccl as `cccl` (nixpkgs-unstable); 26.05 calls it
# `cuda_cccl`, hence the alias. Mirrors hpserver's overlay for plato.
{ src, nixpkgs }:
final: prev:
let
  cudaPkgs = import nixpkgs {
    inherit (prev.stdenv.hostPlatform) system;
    config = {
      allowUnfree = true;
      cudaSupport = true;
      cudaCapabilities = [ "8.9" ];
    };
  };
in
{
  llama-cpp-mainline = cudaPkgs.callPackage "${src}/.devops/nix/package.nix" {
    llamaVersion = "mainline-${src.shortRev or "dirty"}";
    useWebUi = false;
    cudaPackages = cudaPkgs.cudaPackages // {
      cccl = cudaPkgs.cudaPackages.cccl or cudaPkgs.cudaPackages.cuda_cccl;
    };
  };
}

{ config, pkgs, ... }:

{
  # The NixOS NVIDIA module loads only when "nvidia" is in videoDrivers; this
  # does not start an X server.
  services.xserver.videoDrivers = [ "nvidia" ];

  # CUDA programs load libcuda from /run/opengl-driver.
  hardware.graphics.enable = true;

  hardware.nvidia = {
    open = true;
    modesetting.enable = true;
    powerManagement.enable = false;
    # Keeps the GPU initialized with no display or client attached.
    nvidiaPersistenced = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };

  environment.systemPackages = with pkgs; [
    cudaPackages.cudatoolkit
    nvtopPackages.nvidia
  ];
}

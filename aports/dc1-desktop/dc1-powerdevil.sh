# Sourced by /etc/profile (startplasmamobile sources it before Plasma starts).
#
# The DSI panel has no DDC/CI, but PowerDevil still runs its ddcutil monitor
# threads, which wake about twelve times a second and account for most of its
# idle CPU time. Brightness goes through the backlight class device instead.
export POWERDEVIL_NO_DDCUTIL=1

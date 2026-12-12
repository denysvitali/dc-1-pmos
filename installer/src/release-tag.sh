# Shared by the installer builder and the on-device download path. The
# unprefixed latest and build-N tags belong to the legacy postmarketOS port.
default_release_tag=alpine-latest

valid_release_tag() {
	case "$1" in
		*[!A-Za-z0-9._-]*|*..*|*.|*.lock) return 1 ;;
		alpine-latest|dc1-v[A-Za-z0-9]*|pmos-v[A-Za-z0-9]*) return 0 ;;
		alpine-build-[1-9]*)
			case "${1#alpine-build-}" in *[!0-9]*) return 1 ;; esac
			return 0 ;;
		*) return 1 ;;
	esac
}

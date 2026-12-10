#!/bin/sh
# Offline tests for dc1-audio: all twelve mixer settings go to one batched
# amixer call, the result is read back, and the calibrated state is stored
# only when the read-back confirms the whole speaker/DMIC path.
# No root, sound card or ALSA required.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
HELPER="$HERE/../../aports/dc1-audio/dc1-audio"
UCM="$HERE/../../aports/dc1-audio/dc1-ucm-hifi.conf"

fail() { echo "dc1-audio test failed: $*" >&2; exit 1; }
[ -r "$HELPER" ] || fail "missing helper: $HELPER"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin=$tmp/bin
mkdir -p "$bin"
printf ' 0 [mt6789mt6366   ]: mt6789-mt6366 - mt6789-mt6366\n' >"$tmp/cards"

# Fake amixer: log every invocation; record a batch from stdin; answer
# scontents from the fixture.
cat >"$bin/amixer" <<EOS
#!/bin/sh
echo "\$*" >>"$tmp/amixer.calls"
case " \$* " in
*" scontents "*) cat "$tmp/scontents" ;;
*" -s "*) cat >"$tmp/batch" ;;
*) exit 1 ;;
esac
EOS
cat >"$bin/alsactl" <<EOS
#!/bin/sh
echo "\$*" >>"$tmp/alsactl.calls"
EOS
chmod +x "$bin/amixer" "$bin/alsactl"

applied() {
	cat <<'EOS'
Simple mixer control 'ADDA_DL_CH1 DL1_CH1',0
  Capabilities: pswitch pswitch-joined
  Mono: Playback [on]
Simple mixer control 'ADDA_DL_CH1 DL2_CH1',0
  Mono: Playback [off]
Simple mixer control 'ADDA_DL_CH2 DL1_CH2',0
  Mono: Playback [on]
Simple mixer control 'Headphone',0
  Limits: 0 - 18
  Front Left: 18 [100%] [8.00dB]
  Front Right: 18 [100%] [8.00dB]
Simple mixer control 'Lineout',0
  Front Left: 12 [67%] [2.00dB]
  Front Right: 12 [67%] [2.00dB]
Simple mixer control 'Mic Type Mux',0
  Items: 'Idle' 'ACC' 'DMIC' 'DCC' 'DCC_ECM_DIFF' 'DCC_ECM_SINGLE'
  Item0: 'DMIC'
Simple mixer control 'ADDA_DL_GAIN',0
  Limits: 0 - 65535
  Mono: 65535 [100%]
Simple mixer control 'Ext_Speaker_Amp',0
  Mono: Playback [on]
Simple mixer control 'HPL Mux',0
  Items: 'Open' 'LoudSPK Playback' 'Audio Playback' 'Test Mode' 'HP Impedance'
  Item0: 'LoudSPK Playback'
Simple mixer control 'HPR Mux',0
  Items: 'Open' 'LoudSPK Playback' 'Audio Playback' 'Test Mode' 'HP Impedance'
  Item0: 'LoudSPK Playback'
Simple mixer control 'MTKAIF_DMIC',0
  Items: 'Off' 'On'
  Item0: 'Off'
Simple mixer control 'UL1_CH1 ADDA_UL_CH1',0
  Mono: Playback [on]
Simple mixer control 'UL1_CH2 ADDA_UL_CH2',0
  Mono: Playback [on]
EOS
}

run_helper() {
	rm -f "$tmp/amixer.calls" "$tmp/alsactl.calls" "$tmp/batch"
	PATH="$bin:$PATH" DC1_ASOUND_CARDS="$tmp/cards" sh "$HELPER" 2>"$tmp/err"
}

echo "-- one batch, one read-back, then store"
applied >"$tmp/scontents"
run_helper || fail "helper failed on a healthy card"
[ "$(wc -l <"$tmp/amixer.calls" | tr -d ' ')" -eq 2 ] ||
	fail "expected exactly two amixer calls, got: $(cat "$tmp/amixer.calls")"
[ "$(wc -l <"$tmp/batch" | tr -d ' ')" -eq 12 ] || fail "batch is not twelve lines"
grep -qx "sset 'HPL Mux' 'LoudSPK Playback'" "$tmp/batch" || fail "HPL Mux missing"
grep -qx "cset name='Mic Type Mux' DMIC" "$tmp/batch" || fail "DMIC mux missing"
grep -qx "store mt6789mt6366" "$tmp/alsactl.calls" || fail "state was not stored"

echo "-- the batch covers every control the UCM HiFi EnableSequence sets"
for ctl in 'ADDA_DL_CH1 DL1_CH1' 'ADDA_DL_CH2 DL1_CH2' 'HPL Mux' 'HPR Mux' \
	'Headphone' 'Lineout' 'ADDA_DL_GAIN' 'MTKAIF_DMIC' 'Mic Type Mux' \
	'UL1_CH1 ADDA_UL_CH1' 'UL1_CH2 ADDA_UL_CH2' 'Ext_Speaker_Amp'; do
	grep -qF "'$ctl'" "$tmp/batch" || fail "batch lacks $ctl"
	grep -qF "name='$ctl" "$UCM" || fail "UCM lacks $ctl"
done

echo "-- a setting that did not apply skips the store"
for bad in "s/Item0: 'LoudSPK Playback'/Item0: 'Open'/" \
	"s/Front Right: 18 /Front Right: 0 /" \
	"s/Mono: 65535 /Mono: 63311 /" \
	"/'UL1_CH2 ADDA_UL_CH2'/,+1d"; do
	applied | sed "$bad" >"$tmp/scontents"
	run_helper || fail "a mixer mismatch must not fail the service"
	[ ! -e "$tmp/alsactl.calls" ] || fail "stored after a mismatch ($bad)"
	grep -q "did not apply" "$tmp/err" || fail "no warning for $bad"
done

echo "-- no card: fail after the bound"
: >"$tmp/cards"
if PATH="$bin:$PATH" DC1_ASOUND_CARDS="$tmp/cards" timeout 30 sh -c '
	sleep() { :; }; . "$1"' sh "$HELPER" 2>/dev/null; then
	fail "missing card did not fail"
fi

echo "dc1-audio tests passed"

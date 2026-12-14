#!/usr/bin/env bash
# Prepare Qwen4-35B-A3B (Unsloth UD GGUF) for the Strata engine. Idempotent:
# every step writes a receipt naming its inputs and is skipped while the
# receipt still matches. Mirrors setup.py's qwen4_gguf_prepare and
# qwen4_gguf_mtp_rt for the pinned Strata release.
set -euo pipefail

: "${STRATA_MODEL_DIR:?required}"
: "${STRATA_TOOLS:?required}"
: "${STRATA_PYTHON:?required}"
: "${STRATA_GGUF_URL_BASE:?required}"
: "${STRATA_SHARD1_NAME:?required}"
: "${STRATA_SHARD1_REMOTE:?required}"
: "${STRATA_SHARD1_SIZE:?required}"
: "${STRATA_SHARD1_SHA256:?required}"
: "${STRATA_SHARD2_NAME:?required}"
: "${STRATA_SHARD2_REMOTE:?required}"
: "${STRATA_SHARD2_SIZE:?required}"
: "${STRATA_SHARD2_SHA256:?required}"
: "${STRATA_MTP_REPO_URL:?required}"
: "${STRATA_MTP:?required}"
: "${STRATA_VERSION:?required}"

dir=$STRATA_MODEL_DIR
mkdir -p "$dir"
cd "$dir"

say() { printf '%s\n' "$*"; }

# ---- receipts -------------------------------------------------------------

receipt_path() { printf '%s/.%s.receipt' "$dir" "$1"; }

receipt_ok() {
	local name=$1 expected=$2 file
	file=$(receipt_path "$name")
	[[ -f $file && $(<"$file") == "$expected" ]]
}

receipt_write() {
	local file
	file=$(receipt_path "$1")
	printf '%s\n' "$2" >"$file.tmp"
	mv -f "$file.tmp" "$file"
}

# ---- pinned downloads -----------------------------------------------------

fetch_verified() {
	local name=$1 url=$2 size=$3 sha=$4 expected actual
	expected="file=$name size=$size sha256=$sha"
	if [[ -f $name ]] && [[ $(stat -c %s "$name") == "$size" ]] && receipt_ok "$name" "$expected"; then
		say "verified (receipt): $name"
		return 0
	fi
	if [[ ! -f $name ]] || [[ $(stat -c %s "$name") != "$size" ]]; then
		say "downloading $name"
		curl --fail --location --retry 5 --retry-all-errors \
			--continue-at - --output "$name.part" "$url"
		[[ $(stat -c %s "$name.part") == "$size" ]] || {
			say "unexpected size for $name"
			rm -f "$name.part"
			return 1
		}
		mv -f "$name.part" "$name"
	fi
	say "hashing $name"
	actual=$(sha256sum "$name" | cut -d' ' -f1)
	if [[ $actual != "$sha" ]]; then
		say "SHA-256 mismatch for $name"
		rm -f "$name"
		return 1
	fi
	chmod 0440 "$name"
	receipt_write "$name" "$expected"
}

fetch_verified "$STRATA_SHARD1_NAME" "$STRATA_GGUF_URL_BASE/$STRATA_SHARD1_REMOTE" \
	"$STRATA_SHARD1_SIZE" "$STRATA_SHARD1_SHA256"
fetch_verified "$STRATA_SHARD2_NAME" "$STRATA_GGUF_URL_BASE/$STRATA_SHARD2_REMOTE" \
	"$STRATA_SHARD2_SIZE" "$STRATA_SHARD2_SHA256"

# ---- derived files ----------------------------------------------------------

# A step's inputs: the Strata release and the shard it is cut from.
base="strata=$STRATA_VERSION shard1=$STRATA_SHARD1_SHA256"

if ! { [[ -f trunk40.gguf ]] && receipt_ok trunk40 "$base"; }; then
	say "writing the 40-block trunk view (a few minutes)"
	rm -f trunk40.gguf
	"$STRATA_PYTHON" "$STRATA_TOOLS/qwen4_split_gguf.py" \
		--gguf "$STRATA_SHARD1_NAME" --out trunk40.gguf.tmp
	mv -f trunk40.gguf.tmp trunk40.gguf
	receipt_write trunk40 "$base"
	rm -f "$(receipt_path pack)"
fi

if ! { [[ -f pack/native_experts.txt && -f pack/tokenizer/vocab.json ]] && receipt_ok pack "$base"; }; then
	say "packing the trunk for the engine"
	rm -rf pack
	"$STRATA_PYTHON" "$STRATA_TOOLS/iq_pack.py" \
		--gguf trunk40.gguf --out pack --compat-bf16
	receipt_write pack "$base"
fi

profile=expert-profile-40x256.bin
if ! { [[ -f $profile ]] && receipt_ok profile "strata=$STRATA_VERSION"; }; then
	say "writing the uniform expert profile"
	"$STRATA_PYTHON" "$STRATA_TOOLS/qwen4_neutral_profile.py" "$profile"
	receipt_write profile "strata=$STRATA_VERSION"
fi

# The MTP drafter runtime from Qwen's BF16 draft layer (range-fetched, each
# tensor checked against the SHA-256 pinned in mtp_fetch.py).
if [[ $STRATA_MTP == true ]]; then
	mtp_base="strata=$STRATA_VERSION repo=$STRATA_MTP_REPO_URL"
	if ! { [[ -f mtp-rt/dense.bin ]] && receipt_ok mtp-rt "$mtp_base"; }; then
		say "building the MTP drafter (about 1.7 GB to fetch)"
		rm -rf mtp-rt
		mkdir -p mtp-bf16
		"$STRATA_PYTHON" "$STRATA_TOOLS/mtp_fetch.py" fetch --out mtp-bf16 --repo "$STRATA_MTP_REPO_URL"
		"$STRATA_PYTHON" "$STRATA_TOOLS/mtp_pack.py" --src mtp-bf16 --experts q8_0 --out mtp-q8_0.gguf
		"$STRATA_PYTHON" "$STRATA_TOOLS/mtp_rt.py" --gguf mtp-q8_0.gguf --out mtp-rt
		[[ -f mtp-rt/dense.bin ]] || {
			say "the drafter runtime was not written"
			exit 1
		}
		rm -rf mtp-bf16 mtp-q8_0.gguf
		receipt_write mtp-rt "$mtp_base"
	fi
fi

say "Qwen4-35B-A3B is prepared for Strata in $dir"

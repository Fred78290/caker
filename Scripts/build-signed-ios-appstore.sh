#!/bin/bash

# Archives the iPhone/iPad or Apple TV app (iOS/CakerMobile.xcodeproj, one target) for the App Store and exports
# build/appstore-ios/Caker.ipa or build/appstore-tvos/Caker.ipa: the counterpart of build-signed-appstore.sh.
#
# APPSTORE_PLATFORM: ios (the default) or tvos.
#
# usage: ./Scripts/build-signed-ios-appstore.sh [keychain path]
#
# Upload the result like the macOS package:
#   APPSTORE_PLATFORM=ios .ci/upload-appstore.sh   (or APPSTORE_PLATFORM=tvos)
# and submit it for review with .ci/submit-appstore-review.py (APPSTORE_PLATFORM selects the iOS or tvOS platform of
# the com.aldunelabs.caker app, shared with the Mac app, which must exist in App Store Connect).
#
# Signing (team TEAM_ID from .env, else LE7988HTRN):
# - default: automatic signing with -allowProvisioningUpdates. The first run registers the App ID
#   com.aldunelabs.caker if needed and creates its App Store profile for the platform on the developer account. With
#   APP_STORE_CONNECT_API_KEY_ID and APP_STORE_CONNECT_API_KEY_ISSUER_ID set (key in
#   ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8, as for the macOS upload), xcodebuild uses that key instead
#   of an account signed in to Xcode, which is what a CI runner needs. For tvos the archive is left unsigned (then
#   given an ad-hoc signature that holds the entitlements) and only the export signs it for good, so that no Apple TV
#   has to be registered on the account.
# - IOS_PROVISIONING_PROFILE (TVOS_PROVISIONING_PROFILE for tvos)=<profile name>: manual signing with that installed
#   App Store profile and the "Apple Distribution" identity.
# - NO_SIGN=1: archive without signing, to check the release build; nothing is exported.
set -euo pipefail

export SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export KEYCHAIN_PATH=${1:-}

# The platform asked for on the command line wins over one set in .env.
REQUESTED_PLATFORM="${APPSTORE_PLATFORM:-}"

if [ -f "${PROJECT_ROOT}/.env" ]; then
	source "${PROJECT_ROOT}/.env"
fi

APPSTORE_PLATFORM="${REQUESTED_PLATFORM:-${APPSTORE_PLATFORM:-}}"

export BASE_VERSION=${BASE_VERSION:-1.0}
export VERSION="${VERSION:-${BASE_VERSION}.$(git -C "${PROJECT_ROOT}" rev-list --count HEAD)}"
export TEAM_ID=${TEAM_ID:-LE7988HTRN}
export APPSTORE_PLATFORM="${APPSTORE_PLATFORM:-ios}"

case "${APPSTORE_PLATFORM}" in
ios)
	DESTINATION="generic/platform=iOS"
	PROVISIONING_PROFILE="${IOS_PROVISIONING_PROFILE:-}"
	;;
tvos)
	DESTINATION="generic/platform=tvOS"
	PROVISIONING_PROFILE="${TVOS_PROVISIONING_PROFILE:-}"
	;;
*)
	echo "Error: APPSTORE_PLATFORM must be ios or tvos, not ${APPSTORE_PLATFORM}"
	exit 1
	;;
esac

export OUTDIR="${OUTDIR:-${PROJECT_ROOT}/build/appstore-${APPSTORE_PLATFORM}}"
export NO_SIGN=${NO_SIGN:-0}

PROJECT="${PROJECT_ROOT}/iOS/CakerMobile.xcodeproj"
SCHEME=CakerMobile
BUNDLE_ID=com.aldunelabs.caker
ARCHIVE="${OUTDIR}/CakerMobile.xcarchive"
DERIVED_DATA="${PROJECT_ROOT}/.appstore/${APPSTORE_PLATFORM}"
EXPORT_OPTIONS="${OUTDIR}/ExportOptions.plist"

# The project is generated from iOS/project.yml and committed; regenerate it first when asked (needs xcodegen).
if [ "${REGENERATE:-0}" = "1" ]; then
	(cd "${PROJECT_ROOT}/iOS" && xcodegen generate)
fi

rm -rf "${ARCHIVE}" "${OUTDIR}/Caker.ipa"
mkdir -p "${OUTDIR}"

# App Store Connect API key, when present: lets xcodebuild manage signing without an Xcode account.
AUTH_ARGS=()

if [ -n "${APP_STORE_CONNECT_API_KEY_ID:-}" ] && [ -n "${APP_STORE_CONNECT_API_KEY_ISSUER_ID:-}" ]; then
	KEY_PATH="${HOME}/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_API_KEY_ID}.p8"

	if [ -f "${KEY_PATH}" ]; then
		AUTH_ARGS=(-authenticationKeyPath "${KEY_PATH}" -authenticationKeyID "${APP_STORE_CONNECT_API_KEY_ID}" -authenticationKeyIssuerID "${APP_STORE_CONNECT_API_KEY_ISSUER_ID}")
	else
		echo "Warning: ${KEY_PATH} not found, signing with the account signed in to Xcode"
	fi
fi

ARCHIVE_ARGS=(
	-project "${PROJECT}"
	-scheme "${SCHEME}"
	-configuration Release
	-destination "${DESTINATION}"
	-archivePath "${ARCHIVE}"
	-derivedDataPath "${DERIVED_DATA}"
	MARKETING_VERSION="${VERSION}"
	CURRENT_PROJECT_VERSION="${VERSION}"
	DEVELOPMENT_TEAM="${TEAM_ID}"
)

if [ -n "${KEYCHAIN_PATH}" ]; then
	ARCHIVE_ARGS+=(OTHER_CODE_SIGN_FLAGS="--keychain ${KEYCHAIN_PATH}")
fi

if [ "${NO_SIGN}" = "1" ]; then
	SIGNING="none"
	ARCHIVE_ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="")
elif [ -n "${PROVISIONING_PROFILE}" ]; then
	SIGNING="manual"
	ARCHIVE_ARGS+=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" PROVISIONING_PROFILE_SPECIFIER="${PROVISIONING_PROFILE}")
else
	SIGNING="automatic"

	if [ "${APPSTORE_PLATFORM}" = "tvos" ]; then
		# Signing the archive needs a development profile, which Apple only creates for a team with a registered Apple
		# TV. So the archive is unsigned and the export below signs it for the App Store, which needs no device.
		ARCHIVE_ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="")
	else
		ARCHIVE_ARGS+=(-allowProvisioningUpdates CODE_SIGN_STYLE=Automatic ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"})
	fi
fi

echo "Archiving ${BUNDLE_ID} for ${APPSTORE_PLATFORM}, version ${VERSION} (team ${TEAM_ID}, signing: ${SIGNING})"

xcodebuild archive "${ARCHIVE_ARGS[@]}"

# An unsigned archive carries no entitlements, and the export keeps those of the archived signature only: give the tvOS
# app an ad-hoc signature that holds them. A manually signed archive already has them, and NO_SIGN=1 exports nothing.
if [ "${APPSTORE_PLATFORM}" = "tvos" ] && [ "${SIGNING}" = "automatic" ]; then
	codesign --force --sign - --entitlements "${PROJECT_ROOT}/iOS/CakerMobile/CakerMobile-tvOS.entitlements" "${ARCHIVE}"/Products/Applications/*.app
fi

if [ "${NO_SIGN}" = "1" ]; then
	echo "Unsigned archive: ${ARCHIVE} (NO_SIGN=1, nothing exported)"
	exit 0
fi

xml_escape() {
	printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

# Export for App Store Connect: re-signs with the Apple Distribution identity and the App Store profile.
cat > "${EXPORT_OPTIONS}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>export</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>signingStyle</key>
	<string>${SIGNING}</string>
	<key>uploadSymbols</key>
	<true/>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
EOF

if [ "${SIGNING}" = "manual" ]; then
	cat >> "${EXPORT_OPTIONS}" <<EOF
	<key>signingCertificate</key>
	<string>Apple Distribution</string>
	<key>provisioningProfiles</key>
	<dict>
		<key>${BUNDLE_ID}</key>
		<string>$(xml_escape "${PROVISIONING_PROFILE}")</string>
	</dict>
EOF
fi

cat >> "${EXPORT_OPTIONS}" <<EOF
</dict>
</plist>
EOF

EXPORT_ARGS=(-exportArchive -archivePath "${ARCHIVE}" -exportPath "${OUTDIR}" -exportOptionsPlist "${EXPORT_OPTIONS}")

if [ "${SIGNING}" = "automatic" ]; then
	EXPORT_ARGS+=(-allowProvisioningUpdates ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"})
fi

xcodebuild "${EXPORT_ARGS[@]}"

# Without the key-value storage entitlement the Apple TV app finds no certificate in iCloud, and nothing else says so.
if [ "${APPSTORE_PLATFORM}" = "tvos" ]; then
	CHECK_DIR="$(mktemp -d)"
	unzip -q "${OUTDIR}/Caker.ipa" -d "${CHECK_DIR}"
	SIGNED_ENTITLEMENTS="$(codesign -d --entitlements - --xml "${CHECK_DIR}"/Payload/*.app 2>/dev/null)"
	rm -rf "${CHECK_DIR}"

	case "${SIGNED_ENTITLEMENTS}" in
	*com.apple.developer.ubiquity-kvstore-identifier*) ;;
	*)
		echo "Error: ${OUTDIR}/Caker.ipa lacks the iCloud key-value storage entitlement"
		exit 1
		;;
	esac
fi

echo "App Store package: ${OUTDIR}/Caker.ipa (version ${VERSION})"

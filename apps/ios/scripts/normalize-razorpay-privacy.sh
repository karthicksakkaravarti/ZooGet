#!/bin/sh
set -eu

framework="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/RazorpayStandard.framework"
manifest="$framework/PrivacyInfo.xcprivacy"

# Razorpay 1.5.10 uses Apple's display name for email in its privacy manifest.
# Correct the embedded copy while preserving the SDK download and its disclosures.
count=$(/usr/bin/plutil -extract NSPrivacyCollectedDataTypes raw -expect array -o - "$manifest")
index=0
changed=false
while [ "$index" -lt "$count" ]; do
    key="NSPrivacyCollectedDataTypes.$index.NSPrivacyCollectedDataType"
    data_type=$(/usr/bin/plutil -extract "$key" raw -expect string -o - "$manifest")
    if [ "$data_type" = 'Email address' ]; then
        /usr/bin/plutil -replace "$key" -string NSPrivacyCollectedDataTypeEmailAddress "$manifest"
        changed=true
    fi
    index=$((index + 1))
done
/usr/bin/plutil -lint -s "$manifest"

if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    if [ "$changed" = true ]; then
        /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none \
            --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$framework"
    fi
    /usr/bin/codesign --verify --strict "$framework"
fi

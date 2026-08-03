#!/bin/bash

help() {
    cat <<HELP
 Usage: $0 [options...] <arg>

 Options
    -h              show this help
    -f              replace an existing credentials file

 Writes ~/.aws/credentials from environment variables so the scripts here can
 pick an identity with -p. Credentials are read from the environment only, so
 nothing secret is ever stored in this repository.

 Expected in the environment:
    AWS_RO_ACCESS_KEY_ID        read only user       -> profile "default"
    AWS_RO_SECRET_ACCESS_KEY
    AWS_ADMIN_ACCESS_KEY_ID     administrator user   -> profile "admin"
    AWS_ADMIN_SECRET_ACCESS_KEY

 The read only user becomes "default" on purpose. A command run without -p
 then cannot change anything, and reaching for the administrator has to be
 deliberate:

    ./idle_resources.sh -a            read only
    ./idle_resources.sh -a -p admin   administrator

 Either pair may be absent, in which case that profile is skipped. That is
 the normal state when the administrator key is left inactive in IAM until
 it is needed.

 The whole file is rewritten, not merged, so any other profile in it would be
 lost. An existing non empty file is therefore left alone unless -f is given.

HELP
    exit 0
}

while getopts "fh" OPT; do
    case $OPT in
        f) OPT_FORCE=1 ;;
        h) help ;;
        *) exit ;;
    esac
done

shift $((OPTIND - 1))

# Everything below creates files holding secrets, so default them to owner only
# rather than creating them wide and narrowing afterwards.
umask 077

CREDENTIALS=$HOME/.aws/credentials

if [ -s "$CREDENTIALS" ] && [ -z "$OPT_FORCE" ]; then
    echo "error: $CREDENTIALS already exists and would be replaced, not merged" >&2
    echo "       pass -f to overwrite it" >&2
    exit 1
fi

mkdir -p "$(dirname "$CREDENTIALS")"

# Assembled in a sibling temp file and moved into place, so a reader never sees
# a half written credentials file and a failure part way through leaves the
# original untouched. Same directory keeps the move on one filesystem, which is
# what makes it atomic.
STAGED=$(mktemp "$(dirname "$CREDENTIALS")/.credentials.XXXXXX")
trap 'rm -f "$STAGED"' EXIT

WRITTEN=0

# Takes a profile name and the names of the two variables holding its keys, so
# the values themselves stay out of the argument list. Note this hides them
# from other users reading /proc, not from child processes of this script,
# which inherit the environment regardless.
write_profile() {
    # Nothing below should ever be traced, the keys would land in the log.
    set +x

    local profile=$1
    local id_var=$2
    local secret_var=$3

    local id=${!id_var}
    local secret=${!secret_var}

    if [ -z "$id" ] || [ -z "$secret" ]; then
        echo "skip: $profile ($id_var / $secret_var not set)" >&2
        return 1
    fi

    cat >>"$STAGED" <<PROFILE
[$profile]
aws_access_key_id = $id
aws_secret_access_key = $secret

PROFILE

    echo "wrote: $profile"
    WRITTEN=$((WRITTEN + 1))
}

write_profile default AWS_RO_ACCESS_KEY_ID AWS_RO_SECRET_ACCESS_KEY
write_profile admin AWS_ADMIN_ACCESS_KEY_ID AWS_ADMIN_SECRET_ACCESS_KEY

if [ "$WRITTEN" -eq 0 ]; then
    echo "error: no credentials found in the environment, $CREDENTIALS not written" >&2
    exit 1
fi

mv "$STAGED" "$CREDENTIALS"

# END

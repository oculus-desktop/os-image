# Oculus Desktop: always use the UTF-8 variant of the user's locale.
# A locale without a codeset ("en_US") is ISO-8859-1 to glibc, which garbles any character outside it. Accounts
# made by earlier versions of Initial Setup have one in their user record. greetd reads /etc/profile when it
# starts the session, so this covers the desktop as well as login shells.
_oculus_utf8_locale() {
    _oculus_name=${1%%@*}
    _oculus_modifier=${1#"$_oculus_name"}
    case $_oculus_name in
        ""|C|POSIX|*.*) printf '%s' "$1"; return ;;
        *_*) ;;
        ar) _oculus_name=ar_EG ;;
        ca) _oculus_name=ca_ES ;;
        cs) _oculus_name=cs_CZ ;;
        da) _oculus_name=da_DK ;;
        el) _oculus_name=el_GR ;;
        en) _oculus_name=en_US ;;
        ja) _oculus_name=ja_JP ;;
        ko) _oculus_name=ko_KR ;;
        sv) _oculus_name=sv_SE ;;
        uk) _oculus_name=uk_UA ;;
        zh) _oculus_name=zh_CN ;;
        *) _oculus_name=${_oculus_name}_$(printf '%s' "$_oculus_name" | tr '[:lower:]' '[:upper:]') ;;
    esac
    # Only a locale that exists, otherwise leave the value alone
    if locale -a 2>/dev/null | grep -qix "$_oculus_name\.utf-\?8$_oculus_modifier"; then
        printf '%s' "$_oculus_name.UTF-8$_oculus_modifier"
    else
        printf '%s' "$1"
    fi
}

if [ -n "${LANG-}" ]; then
    case $LANG in
        C|POSIX|*.*) ;;
        *) LANG=$(_oculus_utf8_locale "$LANG"); export LANG ;;
    esac
fi
unset -f _oculus_utf8_locale
unset _oculus_name _oculus_modifier

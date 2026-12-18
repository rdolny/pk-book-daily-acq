#!/bin/bash
#
# codziennie.sh - codzienny przebieg z crona (jako root, zob. cron/pk-book-daily-acq):
#
#   1. pk-book-daily-acq.pl jako właściciel katalogu projektu: pobranie
#      zrzutu i kroki 1-3,
#   2. gdy się udało: koha/aktualizuj.pl przez koha-shell (kroki 4-5).
#
# Pełny dziennik: dzienniki/RRRR-MM-DD.log. Podsumowanie (bez wierszy
# postępu i pojedynczych 977) idzie e-mailem na adres z MAILTO, codziennie;
# temat zawiera OK albo BLAD. Bez MAILTO podsumowanie trafia na wyjście.
#
# Zmienne (opcjonalne): PK_INSTANCJA (katalog), PK_PROCESY (8),
# PK_TRZYMAJ_DZIENNIKI (dni, 90). Do testów: PK_GLOWNY, PK_AKTUALIZUJ
# (polecenia zamiast obu kroków) i PK_SENDMAIL.

set -u
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C.UTF-8

KAT=$(dirname "$(dirname "$(readlink -f "$0")")")
DATA=$(date +%F)
INSTANCJA=${PK_INSTANCJA:-katalog}
PROCESY=${PK_PROCESY:-8}
WLASCICIEL=$(stat -c %U "$KAT")
DZIENNIKI=$KAT/dzienniki
LOG=$DZIENNIKI/$DATA.log
SENDMAIL=${PK_SENDMAIL:-/usr/sbin/sendmail -t -oi}

# Cron startuje w katalogu domowym roota, do którego właściciel projektu
# i użytkownik instancji Koha nie mają dostępu (remove_tree z File::Path
# wraca na koniec do katalogu bieżącego i bez dostępu przerywa skrypt)
cd "$KAT" || exit 1

# Polecenie jako właściciel projektu (root: runuser; inaczej wprost)
jako_wlasciciel() {
    if [ "$(id -u)" = 0 ]; then runuser -u "$WLASCICIEL" -- "$@"; else "$@"; fi
}

jako_wlasciciel mkdir -p "$DZIENNIKI" || exit 1
jako_wlasciciel touch "$LOG" || exit 1

# Jeden przebieg naraz
jako_wlasciciel touch "$DZIENNIKI/.lock" || exit 1
exec 9<"$DZIENNIKI/.lock"
flock -n 9 || { echo "codziennie.sh: poprzedni przebieg jeszcze trwa"; exit 1; }

pisz() { echo "$(date +%T) $*" >>"$LOG"; }

pisz "== pk-book-daily-acq.pl"
if [ -n "${PK_GLOWNY:-}" ]; then
    bash -c "$PK_GLOWNY" >>"$LOG" 2>&1
else
    jako_wlasciciel "$KAT/pk-book-daily-acq.pl" >>"$LOG" 2>&1
fi
KOD_GLOWNY=$?
pisz "pk-book-daily-acq.pl: kod $KOD_GLOWNY"

KOD_KOHA=-
if [ "$KOD_GLOWNY" = 0 ]; then
    pisz "== koha/aktualizuj.pl ($INSTANCJA)"
    if [ -n "${PK_AKTUALIZUJ:-}" ]; then
        bash -c "$PK_AKTUALIZUJ" >>"$LOG" 2>&1
    else
        koha-shell "$INSTANCJA" -c "perl $KAT/koha/aktualizuj.pl --data $DATA --procesy $PROCESY" >>"$LOG" 2>&1
    fi
    KOD_KOHA=$?
    pisz "koha/aktualizuj.pl: kod $KOD_KOHA"
else
    pisz "koha/aktualizuj.pl pominięty: pk-book-daily-acq.pl się nie powiódł"
fi

if [ "$KOD_GLOWNY" = 0 ] && [ "$KOD_KOHA" = 0 ]; then STAN=OK; KOD=0; else STAN=BLAD; KOD=1; fi

# Stare dzienniki
find "$DZIENNIKI" -maxdepth 1 -name '????-??-??.log' -mtime +"${PK_TRZYMAJ_DZIENNIKI:-90}" -delete

# Podsumowanie: dziennik bez wierszy postępu i pojedynczych 977 (te są
# tylko policzone), najwyżej 300 wierszy
podsumowanie() {
    echo "Przebieg $DATA: $STAN (pk-book-daily-acq.pl: kod $KOD_GLOWNY, aktualizuj.pl: kod $KOD_KOHA)"
    echo "Dziennik: $LOG"
    echo
    local n977
    n977=$(grep -c '^[0-9:]\{8\} 977 ' "$LOG")
    grep -v -e '^[0-9:]\{8\} postęp:' -e '^[0-9:]\{8\} 977 ' "$LOG" | head -n 300
    [ "$(grep -v -e '^[0-9:]\{8\} postęp:' -e '^[0-9:]\{8\} 977 ' "$LOG" | wc -l)" -gt 300 ] &&
        echo "(… dalsze wiersze w dzienniku)"
    if [ "$n977" -gt 0 ]; then
        echo
        echo "Oznaczone 977: $n977 rekordów:"
        grep '^[0-9:]\{8\} 977 ' "$LOG" | sed 's/^[0-9:]\{8\} 977 //; s/^[^:]*: //; s/; scalony z .*/, scalony/; s/; bez scalenia .*//' | sort | uniq -c
    fi
}

if [ -n "${MAILTO:-}" ]; then
    {
        echo "To: $MAILTO"
        echo "Subject: pk-book-daily-acq $DATA: $STAN"
        echo "MIME-Version: 1.0"
        echo "Content-Type: text/plain; charset=UTF-8"
        echo "Content-Transfer-Encoding: 8bit"
        echo
        podsumowanie
    } | $SENDMAIL || { echo "codziennie.sh: wysłanie poczty nie powiodło się"; podsumowanie; }
else
    podsumowanie
fi

exit $KOD

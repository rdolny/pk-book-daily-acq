#!/usr/bin/perl

# aktualizuj.pl - codzienna aktualizacja rekordów PK w Koha (kroki 4-5).
#
#   sudo koha-shell katalog -c "perl $PWD/koha/aktualizuj.pl [opcje]" 2>&1 | tee -a aktualizuj.log
#
# Uruchamiany po pk-book-daily-acq.pl, który pobiera zrzut i ustala mapę
# instytucji (wyniki/RRRR-MM-DD/instytucje.tsv).
#
#  1. PK_INST: nowe instytucje są dopisywane z kodem jako nazwą.
#  2. Procesy czytają zrzut (każdy co N-ty rekord), budują rekord dla Koha
#     i porównują jego sumę z pk_stan (partiami, zapytaniem po bn_id):
#     - rekordu nie ma w pk_stan: AddBiblio z polem 978 (data dodania),
#     - suma inna albo rekord ma 977 (wrócił do pliku): ModBiblio; 978
#       zostaje, 977 znika,
#     - poza tym rekord zostaje bez zmian.
#     Instytucja, której nie było przy rekordzie, dostaje w 976$d datę
#     zrzutu; daty zapisane wcześniej (pk_stan.nabycia) zostają.
#     Zmienione rekordy i ich wiersze pk_stan zapisują się partiami
#     w jednej transakcji, a po niej trafiają do indeksu Elasticsearch.
#  3. Rekordy z pk_stan bez 977, których nie było w zrzucie, dostają pole
#     977 ze stanem z API BN. Gdy API stanu nie zna (albo nie odpowiada),
#     rekord zostaje bez zmian i jest sprawdzany przy następnym przebiegu.
#     Usunięte w BN dostają w 977$s rekord, z którym je scalono: ten, który
#     ma dziś najwięcej identyfikatorów z ich 852 w poprzednim zrzucie.
#
# Ponowne uruchomienie z tym samym zrzutem niczego nie psuje: rekordy już
# zaktualizowane mają tę samą sumę.

use v5.36;

use Encode qw( decode_utf8 );
use FindBin;
use Fcntl qw( :flock );
use Getopt::Long;
use File::Temp  qw( tempdir );
use Time::HiRes qw( time );

use C4::Context;
use C4::Biblio qw( AddBiblio ModBiblio );
use Koha::AuthorisedValue;
use Koha::Biblios;
use Koha::Database;
use MARC::Field;
use MARC::Record;

require "$FindBin::RealBin/../pk-book-daily-acq.pl";
require "$FindBin::RealBin/wspolne.pl";
our ( $WYNIKI, $USUNIETY, $POZA_PLIK );

my $UZYCIE = <<'EOF';
Użycie: perl koha/aktualizuj.pl [opcje]   (przez koha-shell)

  --data RRRR-MM-DD     zrzut z dane/RRRR-MM-DD i instytucje z wyniki/RRRR-MM-DD
                        (domyślnie ostatni kompletny przebieg)
  --procesy N           procesy (domyślnie 4)
  --partia N            rekordów w jednej transakcji (domyślnie 500)
  --limit N             tylko N pierwszych rekordów zrzutu, bez oznaczania
                        rekordów, których nie ma w pliku
  --maks-znikniete N    gdy z pliku zniknęło więcej rekordów, żaden nie dostaje
                        977 (domyślnie 5000; chroni przed niepełnym zrzutem)
  --proba               bez zapisu: tylko liczy, co by się zmieniło (API BN
                        jest pytane)
  --help
EOF

my %o = ( procesy => 4, partia => 500, limit => 0, proba => 0, 'maks-znikniete' => 5000 );
GetOptions( \%o, 'data=s', 'procesy=i', 'partia=i', 'limit=i', 'maks-znikniete=i', 'proba', 'help' )
  && !@ARGV
  or die $UZYCIE;
print $UZYCIE and exit if $o{help};
die "--procesy i --partia muszą być dodatnie\n" if $o{procesy} < 1 || $o{partia} < 1;

$| = 1;
my $start = time;

# --- dane wejściowe ---------------------------------------------------------

my $data = data_przebiegu( $o{data} );
die "Przebieg $data nie jest kompletny (brak $WYNIKI/$data/.kompletny)\n"
  unless -e "$WYNIKI/$data/.kompletny";
my $plik = plik_zrzutu($data);
my $mapa = wczytaj_mape("$WYNIKI/$data/instytucje.tsv");

# Blokada wspólna z pk-book-daily-acq.pl: aktualizacja nie rusza, póki trwa
# przetwarzanie zrzutu, i nie działa dwa razy naraz (flock nie wymaga
# prawa zapisu do pliku)
open my $blokada, '<', "$WYNIKI/.lock" or die "$WYNIKI/.lock: $!\n";
flock $blokada, LOCK_EX | LOCK_NB
  or die "Trwa przetwarzanie zrzutu albo inna aktualizacja ($WYNIKI/.lock)\n";

# --- kontrola Koha ----------------------------------------------------------

my $dbh    = C4::Context->dbh;
my @bledy  = bledy_koha($dbh);
die "Koha nie jest gotowa do aktualizacji:\n" . join( '', map { "  - $_\n" } @bledy ) if @bledy;

my ($ostatni) = eval { local $dbh->{PrintError} = 0; $dbh->selectrow_array('SELECT MAX(przebieg) FROM pk_stan') };
die "Brak tabeli pk_stan: najpierw pierwsze załadowanie (koha/zaladuj.pl)\n" if $@;
die "pk_stan jest pusta: najpierw pierwsze załadowanie (koha/zaladuj.pl)\n" unless $ostatni;
die "Zrzut $data jest starszy niż stan w Koha ($ostatni)\n" if $data lt $ostatni;

# Kolumna dodano (978$a) doszła po pierwszym załadowaniu; próba jej nie
# zakłada i traktuje wszystkie rekordy jak z pierwszego załadowania
my $kol_dodano = 'dodano';
if ( !eval { local $dbh->{PrintError} = 0; $dbh->selectrow_array('SELECT dodano FROM pk_stan WHERE 1 = 0'); 1 } ) {
    if ( $o{proba} ) {
        $kol_dodano = 'NULL';
        pisz('pk_stan nie ma kolumny dodano: doda ją przebieg bez --proba');
    }
    else {
        $dbh->do('ALTER TABLE pk_stan ADD COLUMN dodano date DEFAULT NULL');
        pisz('pk_stan: dodana kolumna dodano (978$a)');
    }
}

# Kolumna nabycia (976$d) doszła 21.12.2026, tak samo jak dodano
my $kol_nabycia = 'nabycia';
if ( !eval { local $dbh->{PrintError} = 0; $dbh->selectrow_array('SELECT nabycia FROM pk_stan WHERE 1 = 0'); 1 } ) {
    if ( $o{proba} ) {
        $kol_nabycia = 'NULL';
        pisz('pk_stan nie ma kolumny nabycia: doda ją przebieg bez --proba');
    }
    else {
        $dbh->do('ALTER TABLE pk_stan ADD COLUMN nabycia text DEFAULT NULL');
        pisz('pk_stan: dodana kolumna nabycia (976$d)');
    }
}

my $es = preferencja('SearchEngine') eq 'Elasticsearch';

pisz("Zrzut: $plik");
pisz( "Procesy: $o{procesy}, partia: $o{partia}"
      . ( $o{limit} ? ", limit: $o{limit}" : '' )
      . ( $o{proba} ? ', PRÓBA bez zapisu' : '' ) );
pisz('Wyszukiwarka nie jest Elasticsearch: indeks trzeba odświeżyć osobno') unless $es;

# --- PK_INST ----------------------------------------------------------------
#
# Nowa instytucja dostaje kod jako nazwę (bibliotekarz ją uzupełnia).
# Instytucja, która zniknęła z pliku, zostaje: jej kod może być w 976
# rekordów oznaczonych 977.

{
    my %av = kody_pk_inst($dbh);
    my @z_mapy = instytucje_mapy($mapa);
    for my $kod ( grep { !$av{$_} } @z_mapy ) {
        die "Niedozwolony kod instytucji: $kod\n" unless $kod =~ /\A[A-Z0-9_]{1,80}\z/;
        Koha::AuthorisedValue->new(
            { category => 'PK_INST', authorised_value => $kod, lib => $kod, lib_opac => $kod } )->store
          unless $o{proba};
        pisz("NOWA INSTYTUCJA $kod: dopisana do PK_INST z kodem jako nazwą; uzupełnij nazwę w Koha");
    }
    my %w_mapie = map { $_ => 1 } @z_mapy;
    pisz("Instytucji $_ nie ma w dzisiejszym pliku (zostaje w PK_INST)") for sort grep { !$w_mapie{$_} } keys %av;
}

# --- procesy ----------------------------------------------------------------

my $tmp = tempdir( CLEANUP => 1 );

# Indeksuje rekordy w Elasticsearch (wspolne.pl); zwraca liczbę błędów
sub indeksuj ($nry) {
    return 0 if !$es || $o{proba};
    return indeksuj_rekordy($nry);
}

sub aktualizuj_czesc ($nr) {
    my $schema = Koha::Database->schema;
    my $dbh    = C4::Context->dbh;    # po fork DBIx::Class łączy się od nowa
    my ( $wstaw, $zmien );    # próba nie zapisuje (i może nie mieć kolumny dodano)
    if ( !$o{proba} ) {
        $wstaw = $dbh->prepare(
            'INSERT INTO pk_stan (bn_id, biblionumber, suma, instytucje, przebieg, dodano, nabycia) VALUES (?, ?, ?, ?, ?, ?, ?)');
        $zmien = $dbh->prepare(
            'UPDATE pk_stan SET suma = ?, instytucje = ?, stan = NULL, przebieg = ?, nabycia = ? WHERE bn_id = ?');
    }
    my %szukaj;    # zapytania o pk_stan według liczby identyfikatorów
    my %ile = map { $_ => 0 } qw( przeczytane nowe zmienione wrocily bez_zmian odrzucone bledy nieznane bledy_indeksu nabycia );
    my @partia;

    open my $widziane, '>', "$tmp/widziane.$nr" or die "$tmp/widziane.$nr: $!\n";

    # Rekord do zapisu: nowy (AddBiblio) albo zmieniony (ModBiblio)
    my $zapisz_rekord = sub ($p) {
        my $rek = MARC::Record->new_from_usmarc( $p->{iso} );
        if ( my @w = $rek->warnings ) { die "MARC::Record: @w\n" }
        my $opcje = { skip_record_index => 1, disable_autolink => 1 };
        if ( $p->{biblionumber} ) {
            ModBiblio( $rek, $p->{biblionumber}, '', $opcje ) or die "ModBiblio nie zmienił rekordu\n";
            $zmien->execute( $p->{suma}, $p->{inst}, $data, $p->{nabycia}, $p->{id} );
            return $p->{biblionumber};
        }
        my ($bn) = AddBiblio( $rek, '', $opcje );
        die "AddBiblio nie dodał rekordu\n" unless $bn;
        $wstaw->execute( $p->{id}, $bn, $p->{suma}, $p->{inst}, $data, $data, $p->{nabycia} );
        return $bn;
    };

    my $licz = sub ($p) {
        $ile{ $p->{biblionumber} ? ( $p->{wrocil} ? 'wrocily' : 'zmienione' ) : 'nowe' }++;
        $ile{nabycia} += $p->{ile_nabyc};
    };

    my $zapisz = sub {
        return unless @partia;

        # Stan w pk_stan dla całej partii jednym zapytaniem
        my @id = map { $_->{id} } @partia;
        my $sth = $szukaj{ scalar @id } //= $dbh->prepare(
            "SELECT bn_id, biblionumber, suma, stan, $kol_dodano, instytucje, $kol_nabycia FROM pk_stan WHERE bn_id IN ("
              . join( ',', ('?') x @id ) . ')' );
        $sth->execute(@id);
        my %w;
        while ( my @r = $sth->fetchrow_array ) { $w{ $r[0] } = \@r }

        my @do_zapisu;
        for my $p (@partia) {
            my $r = $w{ $p->{id} };
            if ( $r && $r->[2] eq $p->{suma} && !defined $r->[3] ) { $ile{bez_zmian}++; next }
            my $dodano = $r ? $r->[4] : $data;
            my $nab    = nabycia( $r ? @$r[ 5, 6 ] : ( undef, undef ), $p->{inst}, $data );
            my $pola   = dopisz_976d( $p->{pola}, $nab );
            $pola = wstaw_pole( $pola, '978', "  \x1Fa$dodano" ) if defined $dodano;
            push @do_zapisu, {
                %$p,
                iso          => zloz( $p->{r}, $pola ),
                biblionumber => $r ? $r->[1] : undef,
                wrocil       => $r && defined $r->[3],
                nabycia      => zapis_nabyc($nab),
                ile_nabyc    => scalar( grep { $_ eq $data } values %$nab ),
            };
        }
        @partia = ();
        delete @$_{qw( r pola )} for @do_zapisu;

        if ( $o{proba} ) {
            for my $p (@do_zapisu) {
                my $rek = MARC::Record->new_from_usmarc( $p->{iso} );
                if   ( my @w = $rek->warnings ) { $ile{bledy}++; say STDERR "BŁĄD $p->{id}: MARC::Record: @w" }
                else                            { $licz->($p) }
            }
        }
        elsif (@do_zapisu) {
            my @nry;
            if (
                eval {
                    $schema->txn_begin;
                    push @nry, $zapisz_rekord->($_) for @do_zapisu;
                    $schema->txn_commit;
                    1;
                }
              )
            {
                $licz->($_) for @do_zapisu;
            }
            else {
                # Błąd w partii: wycofanie i ponowienie rekord po rekordzie
                eval { $schema->txn_rollback };
                @nry = ();
                for my $p (@do_zapisu) {
                    my $bn;
                    if ( eval { $schema->txn_begin; $bn = $zapisz_rekord->($p); $schema->txn_commit; 1 } ) {
                        push @nry, $bn;
                        $licz->($p);
                        next;
                    }
                    my $e = $@ =~ s/\s+\z//r;
                    eval { $schema->txn_rollback };
                    $ile{bledy}++;
                    say STDERR "BŁĄD $p->{id}: $e";
                }
            }
            $ile{bledy_indeksu} += indeksuj( \@nry );
        }
        zapisz_licznik( "$tmp/licznik.$nr", \%ile );
    };

    my ( $we, $zstd ) = otworz_zrzut($plik);
    my $n = -1;
    local $/ = "\x1D";
    while ( my $r = <$we> ) {
        $n++;
        last if $o{limit} && $n >= $o{limit};
        next if $n % $o{procesy} != $nr - 1;
        $ile{przeczytane}++;

        my ( $pola, $przyczyna, $szcz ) = rozbierz($r);
        if ( !$pola ) {
            # Rekord jest w pliku, więc nie trafi do znikniętych
            my $id = id_awaryjny($r);
            print {$widziane} "$id\n";
            $ile{odrzucone}++;
            say STDERR "ODRZUCONY $id: $przyczyna", ( length $szcz ? " ($szcz)" : '' );
            next;
        }
        my $id = pole( $pola, '001' );
        print {$widziane} "$id\n";

        my ( $nowe, $nieznane ) = pola_koha( $pola, $mapa, $data );
        if (@$nieznane) {
            $ile{nieznane}++;
            say STDERR "NIEZNANY PRZYROSTEK $id: @$nieznane";
        }
        push @partia, {
            id   => $id,
            r    => $r,
            pola => $nowe,
            suma => suma_koha( $r, $nowe ),
            inst => instytucje_976($nowe),
        };
        $zapisz->() if @partia >= $o{partia};
    }
    $zapisz->();
    zapisz_licznik( "$tmp/licznik.$nr", \%ile );
    close $widziane or die "$tmp/widziane.$nr: $!\n";

    kill 'TERM', $zstd if $o{limit} && $zstd;
    close $we;
}

my $porazka = uruchom_procesy(
    $o{procesy},
    \&aktualizuj_czesc,
    sub {
        my $s = liczniki( $tmp, $o{procesy} );
        pisz( sprintf 'postęp: przeczytane %d, nowe %d, zmienione %d, wróciły %d, bez zmian %d',
            map { $s->{$_} // 0 } qw( przeczytane nowe zmienione wrocily bez_zmian ) );
    }
);

my $s = liczniki( $tmp, $o{procesy} );
pisz(
    sprintf 'Zrzut: przeczytane %d, nowe %d, zmienione %d, wróciły do pliku %d, bez zmian %d, '
      . 'odrzucone %d, z nieznanym przyrostkiem %d, błędy %d, błędy indeksu %d',
    map { $s->{$_} // 0 } qw( przeczytane nowe zmienione wrocily bez_zmian odrzucone nieznane bledy bledy_indeksu )
);
pisz( 'Nabycia z datą ' . $data . ' (976$d): ' . ( $s->{nabycia} // 0 ) );

# --- rekordy, których nie ma w pliku ----------------------------------------

my %zn = ( oznaczone => 0, nieznane => 0, scalone => 0, bledy => 0, bledy_indeksu => 0 );
if ( $o{limit} ) {
    pisz('Limit: rekordy, których nie ma w pliku, nie są sprawdzane');
}
elsif ($porazka) {
    pisz('Któryś proces się nie powiódł: rekordy, których nie ma w pliku, nie są sprawdzane');
}
else {
    # Świeże połączenie: przez czas pracy procesów stare mogło wygasnąć
    my $dbh = C4::Context->dbh;
    my %aktywne;
    my $sth = $dbh->prepare('SELECT bn_id, biblionumber FROM pk_stan WHERE stan IS NULL');
    $sth->execute;
    while ( my ( $id, $bn ) = $sth->fetchrow_array ) { $aktywne{$id} = $bn }
    for my $nr ( 1 .. $o{procesy} ) {
        open my $f, '<', "$tmp/widziane.$nr" or die "$tmp/widziane.$nr: $!\n";
        while (<$f>) { chomp; delete $aktywne{$_} }
    }
    my @znikniete = sort keys %aktywne;
    pisz( 'Nie ma w pliku: ' . @znikniete . ' rekordów bez 977' );

    if ( @znikniete > $o{'maks-znikniete'} ) {
        pisz("UWAGA: to więcej niż --maks-znikniete $o{'maks-znikniete'}; zrzut może być niepełny, "
              . 'żaden rekord nie dostaje 977');
        $porazka = 1;
    }
    else {
        # Stan z API BN
        my %stan;
        for my $id (@znikniete) {
            $stan{$id} = stan_w_bn($id);
            next if defined $stan{$id};
            $zn{nieznane}++;
            pisz("NIEZNANY STAN $id: API BN go nie zna albo nie odpowiada; sprawdzony przy następnym przebiegu");
        }

        # Scalenia (977$s) dla usuniętych w BN: identyfikatory 852
        # z poprzedniego zrzutu szukane w dzisiejszym
        my %scal;
        my @usuniete = grep { ( $stan{$_} // '' ) eq $USUNIETY } @znikniete;
        if (@usuniete) {
            my $stary = poprzedni_zrzut($data);
            if ($stary) {
                pisz( 'Scalenia: ' . @usuniete . " rekordów usuniętych w BN, poprzedni zrzut $stary" );
                %scal = %{ scalenia( $stary, $plik, \@usuniete ) };
            }
            else {
                pisz('Scalenia: brak poprzedniego zrzutu w dane/, 977$s nie jest ustalane');
            }
        }

        my $schema = Koha::Database->schema;
        my $zmien  = $dbh->prepare('UPDATE pk_stan SET stan = ?, przebieg = ? WHERE bn_id = ?');
        my @nry;
        for my $id ( grep { defined $stan{$_} } @znikniete ) {
            my $stan = $stan{$id};
            my ( $z_kim, $opis ) = @{ $scal{$id} // [] };
            my $wpis = "977 $id: $stan"
              . ( defined $z_kim ? "; scalony z $z_kim ($opis)" : defined $opis ? "; bez scalenia ($opis)" : '' );
            if ( $o{proba} ) { $zn{oznaczone}++; $zn{scalone}++ if defined $z_kim; pisz($wpis); next }
            my $bn = $aktywne{$id};
            my $ok = eval {
                $schema->txn_begin;
                my $biblio = Koha::Biblios->find($bn) or die "brak biblionumber $bn\n";
                my $rek    = $biblio->metadata->record;
                $rek->delete_fields( $rek->field('977') );
                $rek->insert_fields_ordered(
                    MARC::Field->new(
                        '977', ' ', ' ',
                        a => decode_utf8($stan),
                        d => $data,
                        ( defined $z_kim ? ( s => $z_kim ) : () )
                    )
                );
                ModBiblio( $rek, $bn, $biblio->frameworkcode, { skip_record_index => 1, disable_autolink => 1 } )
                  or die "ModBiblio nie zmienił rekordu\n";
                $zmien->execute( decode_utf8($stan), $data, $id );
                $schema->txn_commit;
                1;
            };
            if ($ok) {
                $zn{oznaczone}++;
                $zn{scalone}++ if defined $z_kim;
                push @nry, $bn;
                pisz($wpis);
            }
            else {
                my $e = $@ =~ s/\s+\z//r;
                eval { $schema->txn_rollback };
                $zn{bledy}++;
                say STDERR "BŁĄD 977 $id: $e";
            }
        }
        $zn{bledy_indeksu} = indeksuj( \@nry );
    }
}

my $czas = time - $start;
pisz(
    sprintf 'Koniec%s: nowe %d, zmienione %d, wróciły do pliku %d, oznaczone 977 %d (w tym scalone %d), '
      . 'stan nieznany %d, błędy %d, błędy indeksu %d; %.0f s',
    $o{proba} ? ' (PRÓBA, nic nie zapisano)' : '',
    ( map { $s->{$_} // 0 } qw( nowe zmienione wrocily ) ),
    $zn{oznaczone}, $zn{scalone}, $zn{nieznane},
    ( $s->{bledy} // 0 ) + $zn{bledy},
    ( $s->{bledy_indeksu} // 0 ) + $zn{bledy_indeksu},
    $czas
);
exit( $porazka || $s->{bledy} || $zn{bledy} || $s->{bledy_indeksu} || $zn{bledy_indeksu} ? 1 : 0 );

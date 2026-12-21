#!/usr/bin/perl

# Uruchomienie: prove t/    Testy nie łączą się z siecią.

use v5.36;
use Test::More;
use File::Temp qw( tempdir );
use File::Path qw( make_path );
use FindBin;

require "$FindBin::Bin/../pk-book-daily-acq.pl";
our ( %opcje, $WYNIKI );

# Składa surowy rekord. Pola: [ tag, treść ]; "$" w treści to separator podpola.
sub surowy (@pola) {
    my ( $kat, $dane ) = ( '', '' );
    for my $p (@pola) {
        my ( $tag, $v ) = @$p;
        $v =~ s/\$/\x1F/g if $tag !~ /^00\d$/;
        $v .= "\x1E";
        $kat .= sprintf '%s%04d%05d', $tag, length $v, length $dane;
        $dane .= $v;
    }
    my $baza = 24 + length($kat) + 1;
    my $dl   = $baza + length($dane) + 1;
    return sprintf( '%05dnam a22%05d i 4500', $dl, $baza ) . "$kat\x1E$dane\x1D";
}


sub ksiazka ( $id, @f852 ) {
    return surowy(
        [ '001', $id ],
        [ '005', '20261216101010.0' ],
        [ '245', '10$aTytuł' ],
        [ '852', '  $b48OMNIS_NETWORK$89910293591805606' ],
        map { [ '852', "  $_" ] } @f852
    );
}

my $UJ_K   = '$b48OMNIS_UJA$8991017180653905067';
my $UJ_E   = '$822728325130005067$j0$h200247 I 1$bBJ$p1003663743$cBJ_MAG';
my $UJ_E2  = '$822728325140005067$j1$bBWF$p1003663744$cBWF';
my $BN_K   = '$b48OMNIS_NLOP$8991047259389705066';
my $BN_E   = '$822449456960005066$j1$h2.602.575$bBN_PL$p30001006412843$cbzdk';
my $LIR_K  = '$b48OMNIS_LIR$8991000000000007891';
my $LIR_K2 = '$b48OMNIS_LIR$8991000000000007909';
my $LIR_E  = '$8224902100007909$j1$bLIR_1_1$p510000134792$cGBP';

# --- rozbierz ---------------------------------------------------------------

{
    my $pola = rozbierz( ksiazka( 'b0000000000001', $UJ_K, $UJ_E ) );
    is( ref $pola, 'ARRAY', 'poprawny rekord' );
    is( pole( $pola, '001' ), 'b0000000000001', 'identyfikator z 001' );
}

sub przyczyna ($r) { my ( undef, $p ) = rozbierz($r); $p }

{
    my $r = ksiazka('b0000000000002');
    my $zly = $r =~ s/245(\d{9})/2X5$1/r;
    is( przyczyna($zly), 'etykieta nietrzycyfrowa', 'etykieta z literą' );
    is( przyczyna( $r =~ s/245(\d{9})/24 $1/r ), 'etykieta nietrzycyfrowa',
        'etykieta ze spacją' );
    is( przyczyna( substr( $r, 0, -1 ) ), 'urwany rekord', 'urwany' );
    is( przyczyna( 'x' . substr( $r, 1 ) ), 'błędna długość w liderze', 'lider' );
    my $baza = substr $r, 12, 5;
    is( przyczyna( substr( $r, 0, 12 ) . sprintf( '%05d', $baza + 1 ) . substr( $r, 17 ) ),
        'błędny adres bazowy', 'adres bazowy' );
    my $dlugie = $r =~ s/245[0-9]{4}/2450099/r;
    is( przyczyna($dlugie), 'błędna pozycja lub długość pola', 'długość pola' );
    my $sep = ksiazka('b0000000000003') =~ s/Tytuł/Tyt\x1Eł/r;
    is( przyczyna($sep), 'liczba pól niezgodna z katalogiem', 'separator w treści' );
    is( przyczyna( surowy( [ '001', 'b1' ], [ '001', 'b2' ] ) ), 'powtórzone pole 001',
        'dwa 001' );
    is( przyczyna( surowy( [ '245', '10$aX' ] ) ), 'brak pola 001', 'bez 001' );
    is( przyczyna( surowy( [ '001', 'b5' ], [ '700', "1 \$aN\$\x0Ed (1837-1889)" ] ) ),
        'znak sterujący w polu', 'znak 0E jako kod podpola' );
    is( ( rozbierz( surowy( [ '001', 'b5' ], [ '700', "1 \$aN\$\x0Ed (1837-1889)" ] ) ) )[2],
        '700 1<20><1F>aN<1F><0E>d<20>(1837-1889)', 'szczegóły: pole i treść' );
    is( przyczyna( surowy( [ '001', 'b5' ], [ '008', "abc\x1Fdef" ] ) ),
        'znak sterujący w polu', 'separator podpola w polu kontrolnym' );
    is( przyczyna( surowy( [ '001', 'b5' ], [ '245', "10\$aA\tB\nC\rD\x7F" ] ) ), undef,
        'tabulator, koniec linii, CR i DEL dozwolone' );
    my ( $pola, undef, $uwaga ) = rozbierz( surowy( [ '001', "b0000000000004\n" ] ) );
    is( pole( $pola, '001' ), 'b0000000000004', 'nowa linia usunięta z 001' );
    is( $uwaga, 'b0000000000004<0A>', 'poprawka zgłoszona' );
    is( pole( scalar rozbierz( surowy( [ '001', " b00 01\xC2\xA0\t" ] ) ), '001' ), 'b0001',
        'spacje, twarda spacja i tabulator usunięte' );
    ok( !defined( ( rozbierz( surowy( [ '001', 'b0000000000004' ] ) ) )[2] ),
        'bez poprawki: brak uwagi' );
    is( przyczyna( surowy( [ '001', 'B0000000000004' ] ) ), 'błędna treść pola 001',
        'wielka litera B' );
    is( przyczyna( surowy( [ '001', 'b00000000a0004' ] ) ), 'błędna treść pola 001',
        'litera wśród cyfr' );
    is( przyczyna( surowy( [ '001', 'b' ] ) ), 'błędna treść pola 001', 'samo b' );
    is( id_awaryjny( surowy( [ '001', "b0000000000004\n" ] ) ), 'b0000000000004',
        'identyfikator mimo śmieci po nim' );
    is( id_awaryjny($zly), 'b0000000000002', 'identyfikator odrzuconego' );
}

# --- pola_852 ---------------------------------------------------------------

{
    my $pola = rozbierz( ksiazka( 'b1', $UJ_K, $UJ_E, $UJ_E2, $BN_K,
            '$8$j1$bXX$p1', '$822449456960005066$j1$bBN_PL$p2' ) );
    my ( $k, $e, $bez ) = pola_852($pola);
    is_deeply( $k,
        { 5067 => '48OMNIS_UJA', 5066 => '48OMNIS_NLOP', 5606 => '48OMNIS_NETWORK' },
        'krótkie pola: przyrostek -> instytucja' );
    is_deeply( $e, { 5067 => { BJ => 1, BWF => 1 }, 5066 => { BN_PL => 1 } },
        'egzemplarze wg przyrostka' );
    is_deeply( $bez, ['XX'], 'egzemplarz bez $8' );

    my ( $mapa, $spory ) = mapa_instytucji(
        { 5067 => { '48OMNIS_UJA' => 10 }, 7909 => { '48OMNIS_LIR' => 5, 'INNA' => 1 } } );
    is( $mapa->{7909}, '48OMNIS_LIR', 'przyrostek -> najczęstsza instytucja' );
    is( scalar @$spory, 1, 'spór zgłoszony' );

    my ( $inst, $bib ) = posiadacze( { map { $_ => [ sort keys %{ $e->{$_} } ] } keys %$e },
        { %$mapa, 5066 => '48OMNIS_NLOP' } );
    is( $inst, '48OMNIS_NLOP|48OMNIS_UJA', 'instytucje' );
    is( $bib, '48OMNIS_NLOP:BN_PL|48OMNIS_UJA:BJ|48OMNIS_UJA:BWF', 'biblioteki' );
    ($inst) = posiadacze( { 1234 => ['A'], 5606 => ['B'] }, { 5606 => '48OMNIS_NETWORK' } );
    is( $inst, '?1234', 'nieznany przyrostek, sieć pominięta' );
}

# --- rekord dla Koha --------------------------------------------------------

is_deeply( [ kody_040( [ [ '040', "  \x1FaKR 283/RD\x1FcKR 283/RD" ] ] ) ], ['KR 283'], '040$a: KR 283/RD -> KR 283' );
is_deeply( [ kody_040( [ [ '040', "  \x1FaKR 282" ] ] ) ], ['KR 282'], '040$a: KR 282 bez zmian' );
is_deeply( [ kody_040( [ [ '040', "  \x1FcKR 282" ] ] ) ], [], '040 bez $a: brak kodu' );

{
    my $d = '2026-12-16';
    is( data_008( '261216s2026    pl', $d ), '2026-12-16', '008: dzisiejsza data' );
    is( data_008( '000101s2000', $d ),     '2000-01-01', '008: rok 00 to 2000' );
    is( data_008( '991231s1999', $d ),     '1999-12-31', '008: rok 99 to 1999' );
    is( data_008( '800101s1980', $d ),     '1980-01-01', '008: rok 80 to 1980' );
    is( data_008( '240229s2024', $d ),     '2024-02-29', '008: 29 lutego w roku przestępnym' );
    is( data_008( '261217s2026', $d ),     undef, '008: data po dniu przebiegu' );
    is( data_008( '270101s2027', $d ),     undef, '008: rok 27 błędny' );
    is( data_008( '790101s1979', $d ),     undef, '008: rok 79 błędny' );
    is( data_008( '250229s2025', $d ),     undef, '008: 29 lutego w roku zwykłym' );
    is( data_008( '001301s2000', $d ),     undef, '008: miesiąc 13' );
    is( data_008( '000100s2000', $d ),     undef, '008: dzień 00' );
    is( data_008( '0001 1s2000', $d ),     undef, '008: niecyfra' );
    is( data_008( '',            $d ),     undef, '008: brak pola' );
    is( data_008( '000229', '2000-12-16' ), '2000-02-29', '008: rok 2000 przestępny' );

    my $mapa = { 5067 => '48OMNIS_UJA', 5066 => '48OMNIS_NLOP', 5606 => '48OMNIS_NETWORK' };
    my $r    = surowy(
        [ '001', 'b0000000000001' ],
        [ '005', '20261216101010.0' ],
        [ '008', '200513s2020    pl            000 0 pol d' ],
        [ '040', '  $aKR U/75MCh$bpol$cKR U/75MCh$dWA N' ],
        [ '040', '  $aKR U /ES/BMaj$aWA N$a/x' ],
        [ '245', '10$aTytuł' ],
        [ '852', "  $UJ_K" ], [ '852', "  $UJ_E" ], [ '852', "  $UJ_E2" ],
        [ '852', "  $BN_K" ], [ '852', "  $BN_E" ],
        [ '852', '  $b48OMNIS_NETWORK$89910293591805606' ],
        [ '852', '  $822000000000001234$j1$bXX$p1' ],
        [ '920', '  $aPK' ],
        [ '975', '  $astare' ],
        [ '979', '  $astare' ],
        [ '999', '  $cstare' ],
    );
    my ( $koha, $nieznane ) = rekord_koha( $r, scalar rozbierz($r), $mapa, $d );
    my $pola = rozbierz($koha);
    is( ref $pola, 'ARRAY', 'rekord dla Koha ma poprawną strukturę' );
    is_deeply( [ map { $_->[0] } @$pola ],
        [qw( 001 005 008 040 040 245 920 975 975 976 976 979 999 )], 'kolejność pól, bez 852' );
    is_deeply( [ map { $_->[1] } grep { $_->[0] eq '975' } @$pola ],
        [ "  \x1FaKR U", "  \x1FaWA N" ], '975: 040$a przed ukośnikiem, bez powtórzeń i pustych' );
    is( scalar( grep { $_->[0] eq '040' && $_->[1] =~ m{75MCh} } @$pola ), 1, '040 bez zmian' );
    is_deeply( [ map { $_->[1] } grep { $_->[0] eq '976' } @$pola ],
        [ "  \x1Fa48OMNIS_NLOP", "  \x1Fa48OMNIS_UJA" ], '976: instytucje z egzemplarzami' );
    is( pole( $pola, '979' ), "  \x1Fa2020-05-13", '979 z 008, stare 979 usunięte' );
    is_deeply( $nieznane, ['1234'], 'nieznany przyrostek zgłoszony' );
    is( substr( $koha, 5, 7 ), substr( $r, 5, 7 ),   'lider 05-11 bez zmian' );
    {
        ( my $marc8 = $r ) =~ s/\A(.{9})a/$1 /s;
        my ($k8) = rekord_koha( $marc8, scalar rozbierz($marc8), $mapa, $d );
        is( substr( $k8, 9, 1 ), 'a', 'lider/09: spacja (MARC-8) zamieniona na a (UTF-8)' );
        is( $k8, $koha, 'poza liderem/09 rekord bez zmian' );
    }
    is( substr( $koha, 17, 7 ), substr( $r, 17, 7 ), 'lider 17-23 bez zmian' );
    like( $koha, qr/Tytuł/, 'treść bez zmian' );

    my ($nowe) = pola_koha( scalar rozbierz($r), $mapa, $d );
    is( instytucje_976($nowe), '48OMNIS_NLOP|48OMNIS_UJA', 'instytucje z 976' );
    my $suma = suma_koha( $r, $nowe );
    like( $suma, qr/\A[0-9a-f]{32}\z/, 'suma kontrolna' );
    my @inne005 = map { $_->[0] eq '005' ? [ '005', '20270101000000.0' ] : $_ } @$nowe;
    is( suma_koha( $r, \@inne005 ), $suma, 'suma nie zależy od 005' );
    my @inny245 = map { $_->[0] eq '245' ? [ '245', "10\x1FaInny" ] : $_ } @$nowe;
    isnt( suma_koha( $r, \@inny245 ), $suma, 'suma zależy od treści' );
    my $lider = $r;
    substr( $lider, 5, 1, 'c' );
    isnt( suma_koha( $lider, $nowe ), $suma, 'suma zależy od lidera' );

    my $bez = surowy( [ '001', 'b2' ], [ '008', '270101' ], [ '245', '10$aX' ] );
    ($koha) = rekord_koha( $bez, scalar rozbierz($bez), $mapa, $d );
    is_deeply( [ map { $_->[0] } @{ rozbierz($koha) } ],
        [qw( 001 008 245 )], 'bez posiadaczy i z błędną datą: bez 976 i 979' );
}

# --- przebieg całości, dwa dni ---------------------------------------------

my $tmp = tempdir( CLEANUP => 1 );
$WYNIKI = "$tmp/wyniki";
make_path($WYNIKI);

sub plik ( $nazwa, @rekordy ) {
    my $p = "$tmp/$nazwa";
    open my $f, '>:raw', $p or die;
    print {$f} @rekordy;
    close $f;
    return $p;
}

sub tsv_plik ($p) {
    open my $f, '<:raw', $p or die "$p: $!";
    return [ map { chomp; [ split /\t/, $_, -1 ] } <$f> ];
}

my @dzien1 = (
    ksiazka( 'b0000000000010', $UJ_K, $UJ_E ),
    ksiazka( 'b0000000000011', $BN_K ),                       # bez egzemplarzy
    ksiazka( 'b0000000000012', $LIR_K, $LIR_E ),              # LIR: 7891 / 7909
    ksiazka( 'b0000000000013', $LIR_K2, $BN_K, $BN_E ),
    ksiazka( 'b0000000000014', $UJ_K, $UJ_E ) =~ s/245(\d{9})/2X5$1/r,
    ksiazka( 'b0000000000015', $UJ_K, $UJ_E ),
    ksiazka( 'b0000000000010', $BN_K, $BN_E ),                # powtórzone 001
    ( map { ksiazka( sprintf( 'b00000000001%02d', $_ ), $BN_K, $BN_E ) } 0 .. 39 ),
);
%opcje = ( procesy => 3, limit => 0 );
make_path("$WYNIKI/2026-12-15");
my $l1 = przetworz( plik( 'd1.marc', @dzien1 ), "$WYNIKI/2026-12-15", '2026-12-15' );

sub instytucje_tsv ($k) {
    my ( undef, @w ) = @{ tsv_plik("$k/instytucje.tsv") };
    return { map { $_->[0] => $_ } @w };
}

{
    my $k = "$WYNIKI/2026-12-15";
    is( $l1->{wszystkie}, 47, 'przeczytane rekordy' );
    is( $l1->{poprawne},  46, 'poprawne' );
    is( $l1->{rozne},     45, 'różne 001' );
    is( $l1->{powtorzone}, 1, 'powtórzone 001' );
    is( $l1->{bez_posiadaczy}, 1, 'krótkie pole bez egz. to nie posiadacz' );
    my $odrz = tsv_plik("$k/odrzucone.tsv");
    is_deeply( [ map { $_->[0] } @$odrz ], ['b0000000000014'], 'odrzucony rekord' );
    is_deeply( tsv_plik("$k/duplikaty.tsv"), [ ['b0000000000010'] ], 'duplikat zapisany' );
    my $inst = instytucje_tsv($k);
    is( $inst->{7909}[1], '48OMNIS_LIR', 'przyrostek egzemplarzy LIR z krótkiego pola innego rekordu' );
    is( $inst->{7909}[3], 1, 'LIR: rekord z egzemplarzem' );
    is( $inst->{5066}[4], 42, 'BN: egzemplarze' );
    ok( -e "$k/.kompletny", 'przebieg kompletny' );
    ok( !-e "$k/rekordy.tsv", 'bez rekordy.tsv' );
}

# Podział na zakresy: każda liczba procesów daje ten sam wynik
for my $p ( 1, 2, 7, 16 ) {
    %opcje = ( procesy => $p, limit => 0 );
    my $k = "$tmp/p$p";
    make_path($k);
    my $l = przetworz( "$tmp/d1.marc", $k, '2026-12-15' );
    is( "$l->{poprawne} $l->{rozne} $l->{powtorzone} $l->{bez_posiadaczy}", '46 45 1 1', "$p procesów: liczniki" );
    is_deeply( instytucje_tsv($k), instytucje_tsv("$WYNIKI/2026-12-15"), "$p procesów: instytucje" );
}

%opcje = ( procesy => 3, limit => 10 );
make_path("$tmp/limit");
is( przetworz( "$tmp/d1.marc", "$tmp/limit", '2026-12-15' )->{wszystkie}, 10, 'limit' );
ok( !-e "$tmp/limit/.kompletny", 'próba nie jest kompletnym przebiegiem' );

# --- 978 i stan z API BN ----------------------------------------------------

{
    my $p = [ [ '001', 'b1' ], [ '976', 'x' ], [ '976', 'y' ], [ '979', 'z' ] ];
    is( join( ' ', map { $_->[0] } @{ wstaw_pole( $p, '978', 'd' ) } ), '001 976 976 978 979',
        '978 między 976 a 979' );
    is( join( ' ', map { $_->[0] } @{ wstaw_pole( [ [ '001', 'b1' ], [ '245', 't' ] ], '978', 'd' ) } ),
        '001 245 978', '978 na końcu' );
    is( scalar @$p, 4, 'lista wejściowa bez zmian' );

    our ( $USUNIETY, $POZA_PLIK );
    my $us  = '{"nextPage":"x","bibs":[{"id":3260768,"deleted":true,"kind":"książka"}]}';
    my $ist = '{"nextPage":"","bibs":[{"id":3260768,"deleted":false}]}';
    my $nic = '{"nextPage":"","bibs":[]}';
    is( stan_z_api( 'b0000003260768', $us, undef ), $USUNIETY, 'API: usunięty' );
    is( stan_z_api( 'b0000003260768', $nic, $ist ), $POZA_PLIK, 'API: istnieje, poza plikiem' );
    is( stan_z_api( 'b0000003260768', $nic, $nic ), undef, 'API: nieznany' );
    is( stan_z_api( 'b0000003260769', $us, $ist ), undef, 'API: inny identyfikator' );
    is( stan_z_api( 'b0000003260768', '<html>błąd', $ist ), $POZA_PLIK, 'API: zła odpowiedź na pierwsze' );
    is( stan_z_api( 'b0000003260768', $ist, undef ), undef, 'API: nieusunięty w odpowiedzi o usunięte' );
}

# --- daty nabycia (976$d) ---------------------------------------------------

{
    my $d = '2026-12-21';
    is_deeply( nabycia( undef, undef, 'A|B', $d ), { A => $d, B => $d }, 'nowy rekord: wszystkie instytucje z datą' );
    is_deeply( nabycia( 'A', undef, 'A|B', $d ), { B => $d }, 'instytucja sprzed zapisywania dat zostaje bez daty' );
    is_deeply( nabycia( 'A|B', 'B=2026-12-20', 'A|B|C', $d ), { B => '2026-12-20', C => $d }, 'znana data zostaje' );
    is_deeply( nabycia( 'A|B', 'B=2026-12-20', 'A', $d ), {}, 'instytucja, która zniknęła, traci datę' );
    is_deeply( nabycia( '', undef, 'A', $d ), { A => $d }, 'rekord wcześniej bez posiadaczy' );
    is_deeply( nabycia( 'A', undef, '', $d ), {}, 'rekord bez posiadaczy' );
    is( zapis_nabyc( { B => $d, A => '2026-12-20' } ), "A=2026-12-20|B=$d", 'zapis dat' );
    is( zapis_nabyc( {} ), undef, 'zapis bez dat' );

    my $p = [ [ '001', 'b1' ], [ '976', "  \x1Fa48OMNIS_UJA" ], [ '976', "  \x1Fa48OMNIS_WSE" ], [ '979', 'z' ] ];
    my $w = dopisz_976d( $p, { '48OMNIS_WSE' => $d } );
    is( $w->[2][1], "  \x1Fa48OMNIS_WSE\x1FdOMNIS_WSE_2026_12_21", '976$d: bez 48, z podkreśleniami' );
    is_deeply( [ @$w[ 0, 1, 3 ] ], [ @$p[ 0, 1, 3 ] ], 'pozostałe pola bez zmian' );
    is( $p->[2][1], "  \x1Fa48OMNIS_WSE", 'lista wejściowa bez zmian' );
    is( instytucje_976($w), '48OMNIS_UJA|48OMNIS_WSE', 'instytucje z 976 mimo $d' );
}

# --- scalenia (977$s) -------------------------------------------------------

{
    my $pola = rozbierz( ksiazka( 'b1', $UJ_K, $UJ_E, $BN_K ) );
    is_deeply(
        [ identyfikatory_852($pola) ],
        [ '8:22728325130005067', '8:991017180653905067', '8:991047259389705066', 'p:5067:1003663743' ],
        'identyfikatory 852 bez strefy sieciowej'
    );

    my $zapisz = sub ( $nazwa, @rek ) {
        my $p = "$tmp/$nazwa";
        open my $f, '>', $p or die;
        print {$f} @rek;
        close $f;
        return $p;
    };
    my $UJ_E3 = '$822728325150005067$j1$bBJ$p1003663745$cBJ_MAG';
    my $stary = $zapisz->(
        'scal-stary.marc',
        ksiazka( 'b0000000000010', $UJ_K, $UJ_E, $UJ_E2 ),          # scalony z b0000000000020 (egzemplarze)
        ksiazka( 'b0000000000011', $BN_K ),                          # scalony z b0000000000021 (tylko MMS ID)
        ksiazka('b0000000000012'),                                   # tylko strefa sieciowa
        ksiazka( 'b0000000000013', $LIR_E ),                         # egzemplarz zniknął
        ksiazka( 'b0000000000014', $UJ_E3, $BN_E ),                  # remis: b0000000000022 i b0000000000023
        ksiazka( 'b0000000000020', '$b48OMNIS_UJA$8991000000000005067' ),
    );
    my $nowy = $zapisz->(
        'scal-nowy.marc',
        ksiazka( 'b0000000000020', $UJ_K, $UJ_E, $UJ_E2 ),
        ksiazka( 'b0000000000021', $BN_K ),
        ksiazka( 'b0000000000022', $UJ_E3 ),
        ksiazka( 'b0000000000023', $BN_E ),
        ksiazka( 'b0000000000024', $UJ_E ),                          # 1 wspólny z b0000000000010, mniej niż b0000000000020
    );
    my $w = scalenia( $stary, $nowy, [qw( b0000000000010 b0000000000011 b0000000000012 b0000000000013 b0000000000014 b0000000000015 )] );
    is( $w->{b0000000000010}[0], 'b0000000000020', 'scalenie po egzemplarzach: najwięcej wspólnych' );
    like( $w->{b0000000000010}[1], qr/\A5 z 5 identyfikatorów 852, inne rekordy: 1\z/, 'opis: liczba wspólnych' );
    is( $w->{b0000000000011}[0], 'b0000000000021', 'scalenie po MMS ID instytucji' );
    is( $w->{b0000000000012}[0], undef, 'bez 852 instytucji: brak' );
    like( $w->{b0000000000012}[1], qr/brak 852/, 'opis braku 852' );
    is( $w->{b0000000000013}[0], undef, 'egzemplarz zniknął: brak' );
    is( $w->{b0000000000014}[0], undef, 'remis: brak' );
    like( $w->{b0000000000014}[1], qr/kilka rekordów.*b0000000000022 b0000000000023/, 'opis remisu' );
    is( $w->{b0000000000015}[0], undef, 'rekordu nie ma w poprzednim zrzucie' );

    system( 'zstd', '-q', '-f', $nowy, '-o', "$nowy.zst" ) == 0 or die 'zstd';
    is( scalenia( $stary, "$nowy.zst", ['b0000000000010'] )->{b0000000000010}[0], 'b0000000000020', 'zrzut .zst' );
}

# --- daty i sprzątanie ------------------------------------------------------

is( dni_wczesniej( '2026-03-01', 1 ), '2026-02-28', 'dzień wcześniej' );
is( dni_wczesniej( '2026-03-30', 1 ), '2026-03-29', 'zmiana czasu' );
{
    our $DANE;
    local $DANE   = "$tmp/s/dane";
    local $WYNIKI = "$tmp/s/wyniki";
    make_path( map { ( "$DANE/$_", "$WYNIKI/$_" ) }
          qw( 2026-12-13 2026-12-14 2026-12-15 2026-12-16 2026-12-14-proba inne ) );
    sprzataj( '2026-12-16', 2 );
    opendir( my $d, $DANE ) or die;
    is_deeply( [ sort grep { !/^\./ } readdir $d ], [qw( 2026-12-15 2026-12-16 inne )],
        'zostają 2 dni i katalogi spoza wzorca' );
    opendir $d, $WYNIKI;
    is( scalar( grep { !/^\./ } readdir $d ), 3, 'wyniki tak samo' );
}

done_testing;

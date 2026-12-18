#!/usr/bin/perl

# pk-book-daily-acq.pl - codzienne przetwarzanie zrzutu książek z Połączonych
# Katalogów (data.bn.org.pl) dla działów gromadzenia.
#
# Kroki 1-3 i budowanie rekordu dla Koha (ładowanie: koha/zaladuj.pl,
# codzienna aktualizacja: koha/aktualizuj.pl):
#   1. odsianie rekordów o błędnej strukturze (w tym etykiety nietrzycyfrowe),
#   2. porównanie z poprzednim przebiegiem (nowe, usunięte, zmienione),
#   3. ustalenie instytucji posiadających egzemplarze (pola 852),
#   4. rekord dla Koha: bez 852, z polami 975, 976 i 979.
#
# Plik jest dzielony na zakresy bajtów, każdy czyta osobny proces. Wszystkie
# dane rekordu są traktowane jako bajty: kody i identyfikatory są w ASCII,
# a pozostała treść przechodzi do plików wynikowych bez zmian.

use v5.36;

use Cwd            qw( abs_path );
use Digest::MD5    qw( md5_hex );
use Fcntl          qw( :flock );
use File::Basename qw( dirname );
use File::Path     qw( make_path remove_tree );
use Getopt::Long;
use HTTP::Tiny;
use JSON::PP;
use POSIX       qw( strftime );
use Time::HiRes qw( time );

my $KORZEN = dirname( abs_path(__FILE__) );
our $WYNIKI = "$KORZEN/wyniki";
our $DANE   = "$KORZEN/dane";
our $URL    = 'https://data.bn.org.pl/db/networks/bibs-ksiazka.marc';
our $ZRZUT  = 'bibs-ksiazka.marc';
our $API    = 'https://data.bn.org.pl/api/networks/bibs.json';

# Strefa sieciowa Almy: jest w prawie każdym rekordzie, ale nie jest
# posiadaczem
our $SIEC = '48OMNIS_NETWORK';
our $PRZYROSTEK_SIECI = '5606';

our %opcje = ( procesy => 0, limit => 0 );

my $start = time;
my $LOG;

# ----------------------------------------------------------------------------
# Krok 1: struktura rekordu
#
# Zwraca listę pól [ tag, treść ] albo ( undef, przyczyna, szczegóły ).
# ----------------------------------------------------------------------------

sub rozbierz ($r) {
    my $dl = length $r;
    return ( undef, 'urwany rekord', '' ) if substr( $r, -1 ) ne "\x1D";
    return ( undef, 'za krótki rekord', $dl ) if $dl < 26;

    my $ld = substr $r, 0, 5;
    return ( undef, 'błędna długość w liderze', "$ld, a rekord ma $dl" )
      if $ld !~ /^[0-9]{5}$/ || $ld != $dl;

    my $baza = substr $r, 12, 5;
    return ( undef, 'błędny adres bazowy', widoczne($baza) )
      if $baza !~ /^[0-9]{5}$/
      || $baza < 25
      || $baza >= $dl
      || ( $baza - 25 ) % 12
      || substr( $r, $baza - 1, 1 ) ne "\x1E";

    my @kat  = unpack '(a3 a4 a5)*', substr( $r, 24, $baza - 25 );
    my @tagi = map { $kat[ 3 * $_ ] } 0 .. @kat / 3 - 1;
    my @zle  = grep { !/^[0-9]{3}$/ } @tagi;
    return ( undef, 'etykieta nietrzycyfrowa', join ' ', map { widoczne($_) } @zle )
      if @zle;

    my @pola;
    for ( my $i = 0 ; $i < @kat ; $i += 3 ) {
        my ( $tag, $ile, $od ) = @kat[ $i .. $i + 2 ];
        return ( undef, 'błędna pozycja lub długość pola', $tag )
          if "$ile$od" !~ /^[0-9]{9}$/
          || $ile < 1
          || $baza + $od + $ile > $dl - 1
          || substr( $r, $baza + $od + $ile - 1, 1 ) ne "\x1E";
        push @pola, [ $tag, substr( $r, $baza + $od, $ile - 1 ) ];
    }

    my $separatory = substr( $r, $baza ) =~ tr/\x1E//;
    return ( undef, 'liczba pól niezgodna z katalogiem',
        "katalog: " . @pola . ", separatory: $separatory" )
      if $separatory != @pola;

    my @f001 = grep { $_->[0] eq '001' } @pola;
    return ( undef, 'brak pola 001', '' ) unless @f001;
    return ( undef, 'powtórzone pole 001', scalar @f001 ) if @f001 > 1;

    # Białe znaki (też twarda spacja) są usuwane; zostać musi "b" i cyfry
    my $f001 = $f001[0][1];
    ( my $id = $f001 ) =~ s/[\t\n\x0B\f\r ]|\xC2\xA0//g;
    return ( undef, 'błędna treść pola 001', widoczne($f001) )
      if $id !~ /\Ab[0-9]+\z/;
    $f001[0][1] = $id;

    # Znaki sterujące niedozwolone w XML 1.0 (w polach kontrolnych także
    # 1F) psują MARCXML zapisany w Koha: rekordu nie da się potem odczytać
    for my $p (@pola) {
        my $zle = $p->[0] lt '010' ? qr/[\x00-\x08\x0B\x0C\x0E-\x1F]/ : qr/[\x00-\x08\x0B\x0C\x0E-\x1D]/;
        return ( undef, 'znak sterujący w polu', "$p->[0] " . widoczne( $p->[1] ) )
          if $p->[1] =~ $zle;
    }

    return \@pola unless wantarray;
    return ( \@pola, undef, $id ne $f001 ? widoczne($f001) : undef );
}

# Identyfikator rekordu, którego nie dało się rozebrać
sub id_awaryjny ($r) {
    my ($id) = $r =~ /\x1E(b[0-9]{6,})/;
    return $id // '?';
}

sub widoczne ($t) {
    return $t =~ s/([^\x21-\x7E])/sprintf '<%02X>', ord $1/ger;
}

sub pole ( $pola, $tag ) {
    my ($p) = grep { $_->[0] eq $tag } @$pola;
    return $p ? $p->[1] : '';
}

# ----------------------------------------------------------------------------
# Krok 3: pola 852
#
# Krótkie 852 ($b i $8) mówi, że rekord jest w katalogu instytucji: $b to kod
# instytucji, $8 to MMS ID rekordu. Pełne 852 to egzemplarz: $8 to ID zasobu,
# $b biblioteka w instytucji. Ostatnie cztery cyfry $8 to kod instytucji
# w Almie i tylko one łączą egzemplarz z instytucją.
#
# Zwraca: { przyrostek => instytucja } z krótkich pól,
#         { przyrostek => { biblioteka => liczba egz. } } z pełnych,
#         [ biblioteki egzemplarzy bez przyrostka ].
# ----------------------------------------------------------------------------

sub pola_852 ($pola) {
    my ( %krotkie, %egz, @bez );
    for my $p ( grep { $_->[0] eq '852' } @$pola ) {
        my ( undef, @pp ) = split /\x1F/, $p->[1];
        my %pod;
        for (@pp) {
            push @{ $pod{ substr $_, 0, 1 } }, substr $_, 1 if length;
        }
        next unless %pod;
        my $s8  = $pod{8}[0] // '';
        my $suf = $s8 =~ /([0-9]{4})$/ ? $1 : '';
        my $b   = czysc( $pod{b}[0] // '' );
        if ( !grep { $_ ne '8' && $_ ne 'b' } keys %pod ) {
            $krotkie{$suf} = $b if $suf ne '' && $b ne '';
        }
        elsif ( $suf eq '' ) {
            push @bez, $b;
        }
        else {
            $egz{$suf}{$b}++;
        }
    }
    return ( \%krotkie, \%egz, \@bez );
}

# Znaki, które w plikach wynikowych służą za separatory
sub czysc ($t) {
    return $t =~ s/[\x00-\x1F|]/ /gr =~ s/^ +| +$//gr;
}

# Zapis egzemplarzy w pliku pośrednim: przyrostek\x1Fbiblioteka\x1F...,
# grupy rozdzielone \x1E, wszystko posortowane
sub zakoduj_egz ($egz) {
    return join "\x1E",
      map { join "\x1F", $_, sort keys %{ $egz->{$_} } } sort keys %$egz;
}

sub odkoduj_egz ($t) {
    return { map { my ( $s, @b ) = split /\x1F/; ( $s => \@b ) } split /\x1E/, $t };
}

# Przyrostek -> instytucja: najczęstszy kod z krótkich pól w całym pliku.
# Pomija strefę sieciową. Zwraca też przyrostki z kilkoma kodami.
sub mapa_instytucji ($pary) {
    my ( %mapa, @spory );
    for my $suf ( sort keys %$pary ) {
        my $p = $pary->{$suf};
        my @k = sort { $p->{$b} <=> $p->{$a} || $a cmp $b } keys %$p;
        $mapa{$suf} = $k[0];
        push @spory, "$suf: " . join ', ', map { "$_ ($p->{$_})" } @k if @k > 1;
    }
    return ( \%mapa, \@spory );
}

# Kolumny instytucji i bibliotek dla rekordu. Nieznany przyrostek: "?PPPP".
sub posiadacze ( $egz, $mapa ) {
    my ( %inst, @bib );
    for my $suf ( sort keys %$egz ) {
        my $i = $mapa->{$suf} // "?$suf";
        next if $i eq $SIEC;
        $inst{$i} = 1;
        push @bib, map { "$i:$_" } @{ $egz->{$suf} };
    }
    return ( join( '|', sort keys %inst ), join( '|', sort @bib ) );
}

# ----------------------------------------------------------------------------
# Krok 4: rekord dla Koha
#
# Z rekordu PK znikają pola 852, a dochodzą 975 (kod instytucji z 040$a bez
# części od ukośnika), 976 (instytucja z egzemplarzami, jedno pole na
# instytucję) i 979 (data utworzenia rekordu z 008/00-05).
# Pola 977 i 978 zależą od stanu w Koha i dopisuje je ładowanie.
# ----------------------------------------------------------------------------

our @POLA_PROJEKTU = qw( 852 975 976 977 978 979 );

# 008/00-05 (rrmmdd) jako RRRR-MM-DD albo undef. Rok 00..rr bieżącego roku to
# 20rr (nie później niż $dzis), 80..99 to 19rr, pozostałe są błędne.
sub data_008 ( $f008, $dzis ) {
    my ( $rr, $mm, $dd ) = $f008 =~ /\A([0-9]{2})([0-9]{2})([0-9]{2})/ or return;
    my $rok_dzis = substr $dzis, 0, 4;
    my $rok =
        $rr >= 80                    ? 1900 + $rr
      : $rr <= $rok_dzis % 100       ? 2000 + $rr
      :                                return;
    return if $mm < 1 || $mm > 12 || $dd < 1 || $dd > dni_w_miesiacu( $rok, $mm );
    my $data = sprintf '%04d-%02d-%02d', $rok, $mm, $dd;
    return if $data gt $dzis;
    return $data;
}

# Kody instytucji z 040$a (wszystkie pola 040 i podpola $a): część przed
# pierwszym ukośnikiem, bez skrajnych spacji, bez pustych i powtórzeń, w
# kolejności wystąpienia. "KR U/75MCh" -> "KR U", "KR 282" bez zmian.
sub kody_040 ($pola) {
    my ( %byl, @kody );
    for my $p ( grep { $_->[0] eq '040' } @$pola ) {
        while ( $p->[1] =~ /\x1Fa([^\x1F]*)/g ) {
            my $kod = $1 =~ s{/.*}{}sr =~ s/\A\s+|\s+\z//gr;
            push @kody, $kod if length $kod && !$byl{$kod}++;
        }
    }
    return @kody;
}

sub dni_w_miesiacu ( $rok, $mies ) {
    return 29 if $mies == 2 && ( $rok % 4 == 0 && $rok % 100 || $rok % 400 == 0 );
    return (qw( 0 31 28 31 30 31 30 31 31 30 31 30 31 ))[$mies];
}

# Pola rekordu dla Koha. $mapa: przyrostek -> instytucja (cały plik).
# Zwraca ( [ pola ], [ nieznane przyrostki ] ); instytucje o nieznanym
# przyrostku nie trafiają do 976.
sub pola_koha ( $pola, $mapa, $dzis ) {
    my ( undef, $egz ) = pola_852($pola);
    my ($inst) = posiadacze( { map { $_ => [] } keys %$egz }, $mapa );
    my ( @znane, @nieznane );
    for ( split /\|/, $inst ) {
        if (/\A\?(.*)/) { push @nieznane, $1 }
        else            { push @znane, $_ }
    }

    my %pomin = map { $_ => 1 } @POLA_PROJEKTU;
    my @nowe  = (
        ( map { [ '975', "  \x1Fa$_" ] } kody_040($pola) ),
        ( map { [ '976', "  \x1Fa$_" ] } @znane ),
    );
    my $data  = data_008( pole( $pola, '008' ), $dzis );
    push @nowe, [ '979', "  \x1Fa$data" ] if defined $data;

    # Nowe pola wchodzą przed pierwsze pole o większej etykiecie
    my @wynik;
    for my $p ( grep { !$pomin{ $_->[0] } } @$pola ) {
        push @wynik, shift @nowe while @nowe && $nowe[0][0] lt $p->[0];
        push @wynik, $p;
    }
    return ( [ @wynik, @nowe ], \@nieznane );
}

# Lider rekordu dla Koha: pozycje 05-11 i 17-23 z rekordu PK, a na 09 zawsze
# "a" (UTF-8). Plik PK jest w UTF-8, ale kilka rekordów ma na 09 spację
# (MARC-8); Koha przy zapisie "konwertowałaby" je z MARC-8 i psuła znaki.
sub lider_koha ($lider) {
    my $l = substr( $lider, 5, 7 ) . substr( $lider, 17, 7 );
    substr( $l, 4, 1, 'a' );
    return $l;
}

# Składa rekord ISO 2709 z liderem jak w lider_koha.
sub zloz ( $lider, $pola ) {
    my ( $kat, $dane ) = ( '', '' );
    for my $p (@$pola) {
        my $v = "$p->[1]\x1E";
        $kat .= sprintf '%s%04d%05d', $p->[0], length $v, length $dane;
        $dane .= $v;
    }
    my $baza = 24 + length($kat) + 1;
    my $dl   = $baza + length($dane) + 1;
    die "Rekord za długi dla ISO 2709: $dl bajtów\n" if $dl > 99999;
    my $l = lider_koha($lider);
    return sprintf( '%05d%s%05d%s', $dl, substr( $l, 0, 7 ), $baza, substr( $l, 7, 7 ) )
      . "$kat\x1E$dane\x1D";
}

# Suma kontrolna rekordu dla Koha: lider (lider_koha) i pola bez 005, bo
# 005 Koha nadpisuje czasem zapisu. Ta sama suma znaczy, że rekordu w Koha
# nie trzeba zmieniać.
sub suma_koha ( $lider, $pola ) {
    return md5_hex( lider_koha($lider),
        map { "$_->[0]$_->[1]\x1E" } grep { $_->[0] ne '005' } @$pola );
}

# Kody instytucji z pól 976, rozdzielone "|"
sub instytucje_976 ($pola) {
    return join '|', map { $_->[1] =~ /\x1Fa([^\x1F]*)/ ? $1 : () } grep { $_->[0] eq '976' } @$pola;
}

# Wstawia pole przed pierwsze pole o większej etykiecie; zwraca nową listę
sub wstaw_pole ( $pola, $tag, $tresc ) {
    my @w = @$pola;
    my $i = 0;
    $i++ while $i < @w && $w[$i][0] le $tag;
    splice @w, $i, 0, [ $tag, $tresc ];
    return \@w;
}

# Stany rekordu, którego nie ma w pliku (977$a)
our $USUNIETY  = 'usunięty w BN';
our $POZA_PLIK = 'poza plikiem książek';

# Stan rekordu z odpowiedzi API BN (bibs.json) na dwa zapytania o ten sam
# identyfikator: z deleted=true (zwraca tylko rekordy usunięte) i bez niego
# (tylko istniejące). Zwraca $USUNIETY, $POZA_PLIK albo undef, gdy API nie
# zna rekordu albo odpowiedź jest niezrozumiała.
sub stan_z_api ( $id, $usuniete, $istniejace ) {
    my ($nr) = $id =~ /\Ab0*([0-9]+)\z/ or return undef;
    my $jest = sub ( $json, $usuniety ) {
        my $d = eval { JSON::PP::decode_json($json) };
        return 0 unless ref $d eq 'HASH' && ref $d->{bibs} eq 'ARRAY';
        return scalar grep {
            ref $_ eq 'HASH'
              && ( $_->{id} // '' ) eq $nr
              && !!$_->{deleted} == !!$usuniety
        } @{ $d->{bibs} };
    };
    return $USUNIETY  if defined $usuniete   && $jest->( $usuniete,   1 );
    return $POZA_PLIK if defined $istniejace && $jest->( $istniejace, 0 );
    return undef;
}

# Pyta API BN o rekord; zwraca stan jak stan_z_api albo undef (także przy
# błędzie sieci: rekord zostanie sprawdzony przy następnym przebiegu)
sub stan_w_bn ( $id, $http = HTTP::Tiny->new( timeout => 60 ) ) {
    my %odp;
    for my $usuniete ( 1, 0 ) {
        my $url = "$API?id=$id&limit=1" . ( $usuniete ? '&deleted=true' : '' );
        my $o;
        for my $proba ( 1 .. 3 ) {
            $o = $http->get($url);
            last if $o->{success};
            sleep 2 * $proba;
        }
        return undef unless $o->{success};
        $odp{$usuniete} = $o->{content};
        my $stan = stan_z_api( $id, $odp{1}, $odp{0} );
        return $stan if defined $stan;
    }
    return undef;
}

# ----------------------------------------------------------------------------
# Scalenia (977$s)
#
# Rekord usunięty w BN przy scaleniu duplikatów oddaje egzemplarze i rekordy
# instytucji innemu rekordowi. Identyfikatory z jego pól 852 w poprzednim
# zrzucie (ID zasobów, MMS ID w instytucjach, kody kreskowe) szuka się
# w dzisiejszym zrzucie; rekord z największą liczbą wspólnych
# identyfikatorów to rekord, z którym scalono.
# ----------------------------------------------------------------------------

# Identyfikatory z pól 852 bez strefy sieciowej: "8:<$8>" (ID zasobu albo
# MMS ID w instytucji) i "p:<przyrostek>:<$p>" (kod kreskowy w instytucji).
# Wartości bez zmian, tak jak w surowym rekordzie (sito w scalenia)
sub identyfikatory_852 ($pola) {
    my %id;
    for my $p ( grep { $_->[0] eq '852' } @$pola ) {
        my ( @s8, @sp );
        for ( split /\x1F/, $p->[1] ) {
            next if length($_) < 2;
            my $k = substr $_, 0, 1;
            if    ( $k eq '8' ) { push @s8, substr $_, 1 }
            elsif ( $k eq 'p' ) { push @sp, substr $_, 1 }
        }
        my $s8 = $s8[0] // next;
        next unless $s8 =~ /([0-9]{4})\z/ && $1 ne $PRZYROSTEK_SIECI;
        my $suf = $1;
        $id{"8:$s8"} = 1;
        $id{"p:$suf:$_"} = 1 for grep { length } @sp;
    }
    return sort keys %id;
}

# Czyta zrzut (także .zst) i woła $cb->( surowy rekord ) dla każdego
sub czytaj_zrzut ( $plik, $cb ) {
    my $we;
    if   ( $plik =~ /\.zst\z/ ) { open $we, '-|', 'zstd', '-dcq', $plik or die "zstd: $!\n" }
    else                        { open $we, '<', $plik or die "$plik: $!\n" }
    binmode $we;
    local $/ = "\x1D";
    while ( my $r = <$we> ) { $cb->($r) }
    close $we or die "Czytanie $plik nie powiodło się\n";
}

# Dla identyfikatorów usuniętych rekordów szuka rekordów, z którymi je
# scalono. $stary: zrzut, w którym usunięte rekordy jeszcze były; $nowy:
# dzisiejszy. Zwraca { id => [ 001 rekordu albo undef, opis ] }.
sub scalenia ( $stary, $nowy, $ids ) {
    my %szukane = map { $_ => 1 } @$ids;
    my ( %ma, %czyj );

    # Poprzedni zrzut: rozbierane są tylko szukane rekordy
    czytaj_zrzut(
        $stary,
        sub ($r) {
            my $id = id_awaryjny($r);
            return unless $szukane{$id};
            my ($pola) = rozbierz($r);
            $pola or return;
            for ( identyfikatory_852($pola) ) { $ma{$id}{$_} = 1; $czyj{$_}{$id} = 1 }
        }
    );

    # Dzisiejszy zrzut: sito na surowych $8 i $p, rozbierane tylko trafienia
    my %sito = map { /\A8:(.*)/ ? ( "8$1" => 1 ) : /\Ap:[0-9]{4}:(.*)/ ? ( "p$1" => 1 ) : () } keys %czyj;
    my %traf;
    czytaj_zrzut(
        $nowy,
        sub ($r) {
            my $jest;
            while ( $r =~ /\x1F([8p][^\x1F\x1E]+)/g ) { if ( $sito{$1} ) { $jest = 1; last } }
            return unless $jest;
            my ($pola) = rozbierz($r);
            $pola or return;
            my $id = pole( $pola, '001' );
            for my $i ( identyfikatory_852($pola) ) {
                $traf{$_}{$id}++ for keys %{ $czyj{$i} // {} };
            }
        }
    );

    my %wynik;
    for my $id (@$ids) {
        if ( !$ma{$id} ) { $wynik{$id} = [ undef, 'brak 852 instytucji w poprzednim zrzucie' ]; next }
        my $k = $traf{$id};
        if ( !$k ) { $wynik{$id} = [ undef, 'identyfikatorów 852 nie ma w żadnym rekordzie' ]; next }
        my @c = sort { $k->{$b} <=> $k->{$a} || $a cmp $b } grep { $_ ne $id } keys %$k;
        if ( !@c ) { $wynik{$id} = [ undef, 'identyfikatory 852 tylko w tym samym rekordzie' ]; next }
        my $ile = scalar keys %{ $ma{$id} };
        if ( @c > 1 && $k->{ $c[0] } == $k->{ $c[1] } ) {
            $wynik{$id} = [ undef, "kilka rekordów z $k->{$c[0]} z $ile identyfikatorów: @c[0, 1]" ];
            next;
        }
        $wynik{$id} = [ $c[0], "$k->{$c[0]} z $ile identyfikatorów 852" . ( @c > 1 ? ', inne rekordy: ' . ( @c - 1 ) : '' ) ];
    }
    return \%wynik;
}

# Surowy rekord PK -> ( rekord ISO 2709 dla Koha, [ nieznane przyrostki ] )
sub rekord_koha ( $r, $pola, $mapa, $dzis ) {
    my ( $nowe, $nieznane ) = pola_koha( $pola, $mapa, $dzis );
    return ( zloz( $r, $nowe ), $nieznane );
}

# ----------------------------------------------------------------------------
# Przebieg równoległy
# ----------------------------------------------------------------------------

sub analizuj ( $plik, $tmp, $procesy ) {
    my $rozmiar = -s $plik or die "Pusty plik: $plik\n";
    my %proc;
    for my $n ( 0 .. $procesy - 1 ) {
        my $od  = int( $rozmiar * $n / $procesy );
        my $do  = int( $rozmiar * ( $n + 1 ) / $procesy );
        my $pid = fork() // die "fork: $!\n";
        if ( !$pid ) {
            my $ok = eval {
                analizuj_zakres( $plik, "$tmp/%s.$n", $od, $do,
                    limit_procesu( $n, $procesy ) );
                1;
            };
            print STDERR "Proces $n: $@" unless $ok;
            STDOUT->flush;
            STDERR->flush;
            POSIX::_exit( $ok ? 0 : 1 );
        }
        $proc{$pid} = $n;
    }
    my @zle;
    while (%proc) {
        my $pid = waitpid( -1, 0 );
        last if $pid < 0;
        my $n = delete $proc{$pid} // next;
        push @zle, $n if $?;
    }
    die "Błąd w procesach: @zle\n" if @zle;

    # Liczniki i pary przyrostek-instytucja ze wszystkich procesów
    my ( %licz, %pary, %egz_suf );
    for my $n ( 0 .. $procesy - 1 ) {
        open my $f, '<:raw', "$tmp/licz.$n" or die "licz.$n: $!\n";
        while ( my $l = <$f> ) {
            chomp $l;
            my ( $co, @k ) = split /\t/, $l;
            if    ( $co eq 'L' ) { $licz{ $k[0] } += $k[1] }
            elsif ( $co eq 'K' ) { $pary{ $k[0] }{ $k[1] } += $k[2] }
            elsif ( $co eq 'E' ) {
                $egz_suf{ $k[0] }{rekordy}     += $k[1];
                $egz_suf{ $k[0] }{egzemplarze} += $k[2];
            }
        }
    }
    return ( \%licz, \%pary, \%egz_suf );
}

sub limit_procesu ( $n, $procesy ) {
    my $limit = $opcje{limit} or return undef;
    return int( $limit / $procesy ) + ( $n < $limit % $procesy ? 1 : 0 );
}

sub analizuj_zakres ( $plik, $wzor, $od, $do, $limit ) {
    my %wy;
    for my $co (qw( rekordy odrzucone bez8 licz )) {
        open $wy{$co}, '>:raw', sprintf( $wzor, $co ) or die "$co: $!\n";
    }
    my ( %licz, %pary, %egz_suf );
    $licz{$_} = 0 for qw( wszystkie poprawne odrzucone );

    open my $we, '<:raw', $plik or die "$plik: $!\n";
    local $/ = "\x1D";
    my $pozycja = $od;
    if ( $od > 0 ) {

        # Cofnięcie o bajt: zakres może zaczynać się dokładnie na granicy rekordów
        seek $we, $od - 1, 0;
        my $reszta = <$we>;
        $pozycja = tell $we;
    }

    while ( $pozycja < $do && !( defined $limit && $licz{wszystkie} >= $limit ) )
    {
        my $r = <$we> // last;
        $pozycja = tell $we;
        $r =~ s/^[\r\n]+//;
        next if $r eq '';
        $licz{wszystkie}++;

        my ( $pola, $przyczyna, $szczegoly ) = rozbierz($r);
        if ( !$pola ) {
            $licz{odrzucone}++;
            $licz{"odrzucone: $przyczyna"}++;
            say { $wy{odrzucone} } tsv( id_awaryjny($r), $przyczyna, $szczegoly );
            next;
        }
        $licz{poprawne}++;
        $licz{'poprawione 001 (usunięte białe znaki)'}++ if defined $szczegoly;
        my $id = pole( $pola, '001' );

        my ( $krotkie, $egz, $bez ) = pola_852($pola);
        $pary{$_}{ $krotkie->{$_} }++ for keys %$krotkie;
        for my $suf ( keys %$egz ) {
            $egz_suf{$suf}{rekordy}++;
            $egz_suf{$suf}{egzemplarze} += $_ for values %{ $egz->{$suf} };
        }
        say { $wy{bez8} } tsv( $id, $_ ) for @$bez;
        $licz{'egzemplarze bez $8'} += @$bez;

        say { $wy{rekordy} } join "\t", $id, czysc( pole( $pola, '005' ) ),
          zakoduj_egz($egz);
    }

    my $l = $wy{licz};
    say {$l} "L\t$_\t$licz{$_}" for sort keys %licz;
    for my $suf ( sort keys %pary ) {
        say {$l} "K\t$suf\t$_\t$pary{$suf}{$_}" for sort keys %{ $pary{$suf} };
    }
    say {$l} "E\t$_\t$egz_suf{$_}{rekordy}\t$egz_suf{$_}{egzemplarze}"
      for sort keys %egz_suf;
    for my $co ( sort keys %wy ) {
        close $wy{$co} or die "Zapis $co: $!\n";
    }
}

sub tsv (@kol) {
    return join "\t", map { ( $_ // '' ) =~ s/[\t\r\n\x1D-\x1F]/ /gr } @kol;
}

# ----------------------------------------------------------------------------
# Scalanie wyników
# ----------------------------------------------------------------------------

sub polecenie (@cmd) {
    system(@cmd) == 0 or die "Błąd polecenia: @cmd\n";
}

sub sortuj ( $cel, @czesci ) {
    local $ENV{LC_ALL} = 'C';
    polecenie( 'sort', '-t', "\t", '-k1,1', '-s', '-S', '20%',
        "--parallel=$opcje{procesy}", '-o', "$cel.tmp", @czesci );
    rename "$cel.tmp", $cel or die "$cel: $!\n";
}

# Plik pośredni (posortowany) -> rekordy.tsv z kodami instytucji.
# Powtórzone 001 trafiają do duplikaty.tsv; zostaje pierwszy rekord.
sub zapisz_rekordy ( $posrednie, $cel, $duplikaty, $mapa ) {
    my %ile = ( rekordy => 0, duplikaty => 0, bez_posiadaczy => 0 );
    my %nieznane;
    open my $we, '<:raw', $posrednie or die "$posrednie: $!\n";
    open my $wy, '>:raw', "$cel.tmp" or die "$cel: $!\n";
    open my $du, '>:raw', $duplikaty or die "$duplikaty: $!\n";
    my $ostatni;
    while ( my $l = <$we> ) {
        chomp $l;
        my ( $id, $f005, $egz ) = split /\t/, $l, 3;
        if ( defined $ostatni && $id eq $ostatni ) {
            say {$du} $id;
            $ile{duplikaty}++;
            next;
        }
        $ostatni = $id;
        my ( $inst, $bib ) = posiadacze( odkoduj_egz( $egz // '' ), $mapa );
        $ile{rekordy}++;
        $ile{bez_posiadaczy}++ if $inst eq '';
        $nieznane{$1}++ while $inst =~ /\?([0-9]{4})/g;
        say {$wy} join "\t", $id, $f005, $inst, $bib;
    }
    close $wy or die "$cel: $!\n";
    close $du or die "$duplikaty: $!\n";
    rename "$cel.tmp", $cel or die "$cel: $!\n";
    return ( \%ile, \%nieznane );
}

sub zapisz_instytucje ( $cel, $mapa, $pary, $egz_suf ) {
    my %suf = map { $_ => 1 } keys %$pary, keys %$egz_suf;
    open my $f, '>:raw', $cel or die "$cel: $!\n";
    say {$f} tsv(qw( przyrostek instytucja rekordy_w_katalogu rekordy_z_egz egzemplarze ));
    for my $s ( sort keys %suf ) {
        my $i = $mapa->{$s} // '?';
        say {$f} tsv( $s, $i, $pary->{$s}{$i} // 0,
            $egz_suf->{$s}{rekordy} // 0, $egz_suf->{$s}{egzemplarze} // 0 );
    }
    close $f or die "$cel: $!\n";
}

# ----------------------------------------------------------------------------
# Krok 2: porównanie z poprzednim przebiegiem
#
# Oba pliki rekordy.tsv są posortowane bajtowo po identyfikatorze i nie mają
# powtórzeń. Zmiana posiadaczy to zmiana listy instytucji (bez bibliotek).
# ----------------------------------------------------------------------------

sub porownaj ( $stary, $nowy, $kat ) {
    my %ile = map { $_ => 0 } qw( nowe usuniete wspolne zmienione_005 zmienieni_posiadacze );
    open my $s, '<:raw', $stary or die "$stary: $!\n";
    open my $n, '<:raw', $nowy  or die "$nowy: $!\n";
    my %wy;
    for my $co (qw( nowe usuniete zmienione-005 zmienieni-posiadacze )) {
        open $wy{$co}, '>:raw', "$kat/$co.tsv" or die "$co: $!\n";
    }

    my $czytaj = sub ($f) {
        my $l = <$f> // return undef;
        chomp $l;
        return [ split /\t/, $l, -1 ];
    };
    my $a = $czytaj->($s);
    my $b = $czytaj->($n);
    while ( $a || $b ) {
        my $por = !$a ? 1 : !$b ? -1 : $a->[0] cmp $b->[0];
        if ( $por < 0 ) {
            say { $wy{usuniete} } join "\t", @$a;
            $ile{usuniete}++;
        }
        elsif ( $por > 0 ) {
            say { $wy{nowe} } join "\t", @$b;
            $ile{nowe}++;
        }
        else {
            $ile{wspolne}++;
            if ( $a->[1] ne $b->[1] ) {
                say { $wy{'zmienione-005'} } join "\t", $b->[0], $a->[1], $b->[1];
                $ile{zmienione_005}++;
            }
            if ( $a->[2] ne $b->[2] ) {
                my %bylo = map { $_ => 1 } split /\|/, $a->[2];
                my %jest = map { $_ => 1 } split /\|/, $b->[2];
                say { $wy{'zmienieni-posiadacze'} } join "\t", $b->[0],
                  join( '|', sort grep { !$bylo{$_} } keys %jest ),
                  join( '|', sort grep { !$jest{$_} } keys %bylo );
                $ile{zmienieni_posiadacze}++;
            }
        }
        $a = $czytaj->($s) if $por <= 0;
        $b = $czytaj->($n) if $por >= 0;
    }
    for my $co ( sort keys %wy ) {
        close $wy{$co} or die "Zapis $co: $!\n";
    }
    return \%ile;
}

# Ostatni kompletny przebieg sprzed dzisiejszego
sub poprzedni_przebieg ($dzis) {
    opendir my $d, $WYNIKI or return undef;
    my @k = sort grep { /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ && $_ lt $dzis
          && -e "$WYNIKI/$_/.kompletny" } readdir $d;
    return @k ? "$WYNIKI/$k[-1]" : undef;
}

# ----------------------------------------------------------------------------
# Pobieranie
# ----------------------------------------------------------------------------

sub pobierz ( $url, $cel ) {
    my $tmp = "$cel.part";
    open my $f, '>:raw', $tmp or die "$tmp: $!\n";
    my $odp = HTTP::Tiny->new( timeout => 300 )->get(
        $url,
        {
            data_callback => sub ( $dane, $ ) {
                print {$f} $dane or die "Zapis $tmp: $!\n";
            }
        }
    );
    close $f or die "Zapis $tmp: $!\n";
    if ( !$odp->{success} ) {
        unlink $tmp;
        die "Pobieranie $url: $odp->{status} $odp->{reason} "
          . ( $odp->{status} == 599 ? $odp->{content} : '' ) . "\n";
    }
    my $oczekiwany = $odp->{headers}{'content-length'};
    my $pobrany = -s $tmp // 0;
    if ( defined $oczekiwany && $oczekiwany != $pobrany ) {
        unlink $tmp;
        die "Pobieranie $url: plik ma $pobrany bajtów zamiast $oczekiwany\n";
    }
    rename $tmp, $cel or die "$cel: $!\n";
    return $odp->{headers}{'last-modified'} // '';
}

# ----------------------------------------------------------------------------

sub komunikat ($tekst) {
    my $l = sprintf "%6d s  %s\n", time - $start, $tekst;
    print $l;
    print {$LOG} $l if $LOG;
}

sub liczba_rdzeni () {
    my $n = `nproc 2>/dev/null` // '';
    return $n =~ /^(\d+)/ && $1 > 0 ? $1 : 4;
}

sub przetworz ( $plik, $kat, $dzis ) {
    my $pelny   = !$opcje{limit};
    my $procesy = $opcje{procesy};
    my $tmp     = "$kat/.tmp";
    remove_tree($tmp);
    make_path($tmp);
    my @n = 0 .. $procesy - 1;

    komunikat("Analiza $plik, liczba procesów: $procesy");
    my ( $licz, $pary, $egz_suf ) = analizuj( $plik, $tmp, $procesy );
    komunikat("Rekordy: $licz->{wszystkie}, poprawne: $licz->{poprawne}, "
          . "odrzucone: $licz->{odrzucone}" );
    komunikat("  $_: $licz->{$_}") for sort grep { /^odrzucone: / } keys %$licz;
    komunikat("Poprawione 001 (usunięte białe znaki): $_")
      for grep { $_ } $licz->{'poprawione 001 (usunięte białe znaki)'};

    sortuj( "$kat/odrzucone.tsv", map { "$tmp/odrzucone.$_" } @n );
    sortuj( "$kat/egzemplarze-bez-8.tsv", map { "$tmp/bez8.$_" } @n );
    sortuj( "$tmp/rekordy", map { "$tmp/rekordy.$_" } @n );

    my ( $mapa, $spory ) = mapa_instytucji($pary);
    komunikat( 'Instytucje: ' . ( keys %$mapa ) . ' przyrostków' );
    komunikat("  UWAGA: przyrostek z kilkoma instytucjami, $_") for @$spory;
    zapisz_instytucje( "$kat/instytucje.tsv", $mapa, $pary, $egz_suf );

    my ( $ile, $nieznane ) =
      zapisz_rekordy( "$tmp/rekordy", "$kat/rekordy.tsv", "$kat/duplikaty.tsv",
        $mapa );
    komunikat("Zapisane rekordy: $ile->{rekordy}, bez posiadaczy: "
          . "$ile->{bez_posiadaczy}, powtórzone 001: $ile->{duplikaty}" );
    komunikat( 'Egzemplarze bez $8: ' . ( $licz->{'egzemplarze bez $8'} // 0 ) )
      if $licz->{'egzemplarze bez $8'};
    komunikat("  UWAGA: nieznany przyrostek $_ w $nieznane->{$_} rekordach")
      for sort keys %$nieznane;

    if ($pelny) {
        my $poprzedni = poprzedni_przebieg($dzis);
        if ($poprzedni) {
            my $p = porownaj( "$poprzedni/rekordy.tsv", "$kat/rekordy.tsv", $kat );
            komunikat( "Względem $poprzedni: nowe $p->{nowe}, usunięte "
                  . "$p->{usuniete}, wspólne $p->{wspolne}, w tym zmienione "
                  . "005: $p->{zmienione_005}, zmienieni posiadacze: "
                  . $p->{zmienieni_posiadacze} );
        }
        else {
            komunikat('Brak poprzedniego przebiegu: wszystkie rekordy są nowe');
        }
        open my $f, '>', "$kat/.kompletny" or die ".kompletny: $!\n";
        close $f;
    }
    remove_tree($tmp);
}

# Data RRRR-MM-DD przesunięta o podaną liczbę dni
sub dni_wczesniej ( $data, $dni ) {
    my ( $r, $m, $d ) = split /-/, $data;
    my $t = POSIX::mktime( 0, 0, 12, $d, $m - 1, $r - 1900 );
    return strftime( '%Y-%m-%d', localtime( $t - 86400 * $dni ) );
}

# Usuwa katalogi dni (RRRR-MM-DD, także -proba) starsze niż ostatnie $dni dni
sub sprzataj ( $data, $dni ) {
    return unless $dni;
    my $granica = dni_wczesniej( $data, $dni - 1 );
    for my $kat ( $DANE, $WYNIKI ) {
        opendir my $d, $kat or next;
        for my $k ( sort readdir $d ) {
            next unless $k =~ /^([0-9]{4}-[0-9]{2}-[0-9]{2})(?:-proba)?$/;
            next if $1 ge $granica;
            remove_tree("$kat/$k");
            komunikat("Usunięto $kat/$k");
        }
    }
}

sub spakuj ($plik) {
    unlink "$plik.zst";
    polecenie( 'zstd', '-q', '-T0', '--rm', $plik, '-o', "$plik.zst" );
}

sub rozpakuj ($zst) {
    ( my $plik = $zst ) =~ s/\.zst$//;
    polecenie( 'zstd', '-q', '-d', '-T0', '-f', $zst, '-o', $plik );
    return $plik;
}

my $UZYCIE = <<'EOF';
Użycie: pk-book-daily-acq.pl [opcje]

  --local          zrzut już pobrany do dane/RRRR-MM-DD/ zamiast pobierania
  --data RRRR-MM-DD  data zrzutu i przebiegu (domyślnie: dzisiaj)
  --plik ŚCIEŻKA   gotowy plik ISO 2709 (nie jest pakowany ani usuwany)
  --limit N        najwyżej N rekordów (próba: wyniki w katalogu RRRR-MM-DD-proba,
                   bez porównania z poprzednim przebiegiem)
  --procesy N      liczba procesów (domyślnie: liczba rdzeni)
  --trzymaj N      dni, z których zostają zrzuty i wyniki (2; 0: bez usuwania)
  --help           ten opis
EOF

sub main () {
    $| = 1;
    $opcje{trzymaj} = 2;
    GetOptions( \%opcje, 'local', 'data=s', 'plik=s', 'limit=i', 'procesy=i',
        'trzymaj=i', 'help' )
      && !@ARGV
      or die $UZYCIE;
    if ( $opcje{help} ) { print $UZYCIE; return }
    die "--plik i --local wykluczają się\n" if $opcje{plik} && $opcje{local};
    die "Brak pliku $opcje{plik}\n" if $opcje{plik} && !-s $opcje{plik};
    die "Wartości liczbowe nie mogą być ujemne\n"
      if grep { $opcje{$_} < 0 } qw( limit procesy trzymaj );
    my $data = $opcje{data} // strftime( '%Y-%m-%d', localtime );
    die "Błędna data: $data\n"
      unless $data =~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/
      && dni_wczesniej( $data, 0 ) eq $data;
    $opcje{procesy} ||= liczba_rdzeni();

    make_path( $WYNIKI, $DANE );
    open my $blokada, '>', "$WYNIKI/.lock" or die "$WYNIKI/.lock: $!\n";
    flock $blokada, LOCK_EX | LOCK_NB or die "Skrypt jest już uruchomiony\n";

    my $kat = "$WYNIKI/$data" . ( $opcje{limit} ? '-proba' : '' );
    remove_tree($kat);
    make_path($kat);
    open $LOG, '>', "$kat/przebieg.log" or die "przebieg.log: $!\n";
    $LOG->autoflush(1);

    # Zrzut: --plik zostaje bez zmian; pobrany jest po przetworzeniu pakowany,
    # a rozpakowany z .zst usuwany
    my $plik = $opcje{plik};
    my $po;
    if ( !$plik ) {
        make_path("$DANE/$data");
        $plik = "$DANE/$data/$ZRZUT";
        if ( $opcje{local} ) {
            if ( -s $plik ) {
                $po = 'spakuj';
            }
            elsif ( -s "$plik.zst" ) {
                komunikat("Rozpakowuję $plik.zst");
                rozpakuj("$plik.zst");
                $po = 'usun';
            }
            else {
                die "Brak pliku $plik ani $plik.zst\n";
            }
        }
        else {
            komunikat("Pobieram $URL");
            my $zmiana = pobierz( $URL, $plik );
            komunikat( 'Pobrano ' . ( -s $plik ) . " bajtów, Last-Modified: $zmiana" );
            $po = 'spakuj';
        }
    }

    przetworz( $plik, $kat, $data );

    if ( ( $po // '' ) eq 'spakuj' ) {
        komunikat("Pakuję $plik");
        spakuj($plik);
        komunikat( "Spakowano: " . ( -s "$plik.zst" ) . ' bajtów' );
    }
    elsif ( ( $po // '' ) eq 'usun' ) {
        unlink $plik;
    }
    sprzataj( strftime( '%Y-%m-%d', localtime ), $opcje{trzymaj} );
    komunikat("Wyniki w $kat");
}

main() unless caller;

1;

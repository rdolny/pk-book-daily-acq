# wspolne.pl - wspólne części skryptów ładujących do Koha (zaladuj.pl,
# aktualizuj.pl): wybór zrzutu, mapa instytucji, kontrola Koha, czytanie
# zrzutu przez procesy i ich liczniki.

use v5.36;

use POSIX       qw( strftime WNOHANG );
use Time::HiRes qw( time );

our ( $DANE, $WYNIKI, $ZRZUT, $SIEC );

sub pisz ($t) { say strftime( '%H:%M:%S ', localtime ), $t }

# Data przebiegu: podana albo ostatni kompletny przebieg w wyniki/
sub data_przebiegu ($data) {
    $data //= do {
        my @k = sort map { m{/([0-9]{4}-[0-9]{2}-[0-9]{2})/\.kompletny\z} ? $1 : () }
          glob "$WYNIKI/*/.kompletny";
        $k[-1] or die "Brak kompletnego przebiegu w $WYNIKI\n";
    };
    die "Zła data: $data\n" unless $data =~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/;
    return $data;
}

# Zrzut z dane/RRRR-MM-DD, rozpakowany albo .zst
sub plik_zrzutu ($data) {
    my $plik = "$DANE/$data/$ZRZUT";
    $plik .= '.zst' if !-e $plik && -e "$plik.zst";
    die "Brak zrzutu $DANE/$data/$ZRZUT(.zst)\n" unless -e $plik;
    return $plik;
}

# Ostatni zrzut w dane/ sprzed podanej daty albo undef
sub poprzedni_zrzut ($data) {
    my @d = sort grep { $_ lt $data } map { m{/([0-9]{4}-[0-9]{2}-[0-9]{2})\z} ? $1 : () } glob "$DANE/*";
    for my $d ( reverse @d ) {
        my $p = "$DANE/$d/$ZRZUT";
        return $p       if -e $p;
        return "$p.zst" if -e "$p.zst";
    }
    return undef;
}

# instytucje.tsv -> { przyrostek => instytucja }
sub wczytaj_mape ($p) {
    open my $f, '<', $p or die "$p: $!\n";
    my $n = <$f>;
    die "$p: nieoczekiwany nagłówek\n" unless $n =~ /^przyrostek\tinstytucja\t/;
    my %m;
    while (<$f>) {
        chomp;
        my ( $s, $i ) = split /\t/;
        $m{$s} = $i if $s =~ /\A[0-9]{4}\z/;
    }
    die "$p: pusta mapa instytucji\n" unless %m;
    return \%m;
}

# Instytucje z mapy, które powinny być w PK_INST (bez strefy sieciowej)
sub instytucje_mapy ($mapa) {
    return sort grep { $_ ne $SIEC } keys %{ { map { $_ => 1 } values %$mapa } };
}

sub preferencja ($n) { C4::Context->preference($n) // '' }

# Ustawienia Koha wymagane do zapisu rekordów; zwraca listę braków
sub bledy_koha ($dbh) {
    my @bledy;
    push @bledy, 'marcflavour nie jest MARC21' if preferencja('marcflavour') ne 'MARC21';
    push @bledy, 'CataloguingLog jest włączone (każdy rekord trafiłby do action_logs)'
      if preferencja('CataloguingLog');
    push @bledy, 'OAI-PMH:AutoUpdateSets jest włączone' if preferencja('OAI-PMH:AutoUpdateSets');
    my ($pola_fw) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM marc_tag_structure
           WHERE frameworkcode = '' AND tagfield IN ('975','976','977','978','979')}
    );
    push @bledy, 'domyślny framework nie ma pól 975-979 (koha/framework.sql)' if $pola_fw != 5;
    return @bledy;
}

# Indeksuje rekordy w Elasticsearch od razu (bez kolejki zadań Koha);
# błędy wypisuje i zwraca ich liczbę
sub indeksuj_rekordy ($nry) {
    return 0 unless @$nry;
    state $indekser = do {
        require Koha::SearchEngine::Elasticsearch::Indexer;
        Koha::SearchEngine::Elasticsearch::Indexer->new( { index => 'biblios' } );
    };
    my $odp = eval { $indekser->update_index($nry) };
    if ( !$odp ) {
        my $e = ( $@ || 'brak odpowiedzi' ) =~ s/\s+\z//r;
        say STDERR "BŁĄD INDEKSU (", scalar @$nry, " rekordów: @$nry): $e";
        return scalar @$nry;
    }
    return 0 unless $odp->{errors};
    my $ile = 0;
    for my $el ( @{ $odp->{items} } ) {
        my $b = $el->{index}{error} or next;
        $ile++;
        say STDERR "BŁĄD INDEKSU biblionumber $el->{index}{_id}: $b->{type}: $b->{reason}";
    }
    return $ile;
}

# Kody w PK_INST
sub kody_pk_inst ($dbh) {
    return map { $_->[0] => 1 } @{
        $dbh->selectall_arrayref(
            q{SELECT authorised_value FROM authorised_values WHERE category = 'PK_INST'})
    };
}

# Otwiera zrzut do czytania; zwraca ( uchwyt, pid zstd albo undef )
sub otworz_zrzut ($plik) {
    my ( $we, $zstd );
    if ( $plik =~ /\.zst\z/ ) { $zstd = open $we, '-|', 'zstd', '-dcq', $plik or die "zstd: $!\n" }
    else                      { open $we, '<', $plik or die "$plik: $!\n" }
    binmode $we;
    return ( $we, $zstd );
}

# Liczniki procesów: każdy zapisuje swoje do pliku, rodzic je sumuje
sub zapisz_licznik ( $plik, $ile ) {
    open my $f, '>', "$plik.tmp" or die "$plik.tmp: $!\n";
    print {$f} map { "$_\t$ile->{$_}\n" } sort keys %$ile;
    close $f or die "$plik.tmp: $!\n";
    rename "$plik.tmp", $plik or die "$plik: $!\n";
}

sub liczniki ( $tmp, $procesy ) {
    my %s;
    for my $nr ( 1 .. $procesy ) {
        open my $f, '<', "$tmp/licznik.$nr" or next;
        while (<$f>) { chomp; my ( $k, $v ) = split /\t/; $s{$k} += $v }
    }
    return \%s;
}

# Uruchamia $procesy procesów: $praca->($nr) w każdym. Co minutę woła
# $postep->(). Zwraca 1, gdy któryś proces zakończył się błędem.
sub uruchom_procesy ( $procesy, $praca, $postep ) {
    my %dzieci;
    for my $nr ( 1 .. $procesy ) {
        my $pid = fork // die "fork: $!\n";
        if ( !$pid ) {
            my $kod = eval { $praca->($nr); 0 } // do { print STDERR "[$nr] PRZERWANY: $@"; 1 };
            STDOUT->flush;
            STDERR->flush;
            POSIX::_exit($kod);
        }
        $dzieci{$pid} = $nr;
    }
    my ( $porazka, $ostatnio ) = ( 0, time );
    while (%dzieci) {
        my $pid = waitpid -1, WNOHANG;
        if ( $pid > 0 ) {
            if ($?) { $porazka = 1; pisz("Proces $dzieci{$pid} zakończył się błędem ($?)") }
            delete $dzieci{$pid};
            next;
        }
        sleep 1;
        if ( time - $ostatnio >= 60 ) {
            $ostatnio = time;
            $postep->();
        }
    }
    return $porazka;
}

1;

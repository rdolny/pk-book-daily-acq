#!/usr/bin/perl

# zaladuj.pl - pierwsze załadowanie rekordów z PK do Koha.
#
#   sudo koha-shell katalog -c "perl $PWD/koha/zaladuj.pl [opcje]" 2>&1 | tee zaladuj.log
#
# Jeden proces czyta zrzut (także spakowany zstd) i rozdziela rekordy między
# procesy ładujące. Każdy proces buduje rekord dla Koha (bez 852, z 976
# i 979) i dodaje go przez AddBiblio bez indeksowania, partiami: rekordy
# partii i ich wiersze w pk_stan zapisują się w jednej transakcji. Po
# przerwaniu kolejne uruchomienie pomija rekordy, które są już w pk_stan.
# Indeks Elasticsearch przebudowuje się na końcu osobno.

use v5.36;

use FindBin;
use Getopt::Long;
use File::Temp  qw( tempdir );
use POSIX       qw( strftime );
use Time::HiRes qw( time );

use C4::Context;
use C4::Biblio qw( AddBiblio );
use Koha::Database;
use MARC::Record;

require "$FindBin::RealBin/../pk-book-daily-acq.pl";
our ( $DANE, $WYNIKI, $ZRZUT, $SIEC );

my $UZYCIE = <<'EOF';
Użycie: perl koha/zaladuj.pl [opcje]   (przez koha-shell)

  --data RRRR-MM-DD  zrzut z dane/RRRR-MM-DD i instytucje z wyniki/RRRR-MM-DD
                     (domyślnie ostatni kompletny przebieg)
  --procesy N        procesy ładujące (domyślnie 4)
  --partia N         rekordów w jednej transakcji (domyślnie 500)
  --limit N          tylko N pierwszych rekordów zrzutu
  --proba            bez zapisu do bazy: buduje i sprawdza rekordy
  --help
EOF

my %o = ( procesy => 4, partia => 500, limit => 0, proba => 0 );
GetOptions( \%o, 'data=s', 'procesy=i', 'partia=i', 'limit=i', 'proba', 'help' )
  or die $UZYCIE;
print $UZYCIE and exit if $o{help};
die "--procesy i --partia muszą być dodatnie\n" if $o{procesy} < 1 || $o{partia} < 1;

my $start = time;
sub pisz ($t) { say strftime( '%H:%M:%S ', localtime ), $t }

# --- dane wejściowe ---------------------------------------------------------

my $data = $o{data} // do {
    my @k = sort map { m{/([0-9]{4}-[0-9]{2}-[0-9]{2})/\.kompletny\z} ? $1 : () }
      glob "$WYNIKI/*/.kompletny";
    $k[-1] or die "Brak kompletnego przebiegu w $WYNIKI\n";
};
die "Zła data: $data\n" unless $data =~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/;

my $plik = "$DANE/$data/$ZRZUT";
$plik .= '.zst' if !-e $plik && -e "$plik.zst";
die "Brak zrzutu $DANE/$data/$ZRZUT(.zst)\n" unless -e $plik;

my $mapa = wczytaj_mape("$WYNIKI/$data/instytucje.tsv");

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

# --- kontrola Koha ----------------------------------------------------------

my $dbh = C4::Context->dbh;

sub preferencja ($n) { C4::Context->preference($n) // '' }

my @bledy;
push @bledy, 'marcflavour nie jest MARC21' if preferencja('marcflavour') ne 'MARC21';
push @bledy, 'CataloguingLog jest włączone (każdy rekord trafiłby do action_logs)'
  if preferencja('CataloguingLog');
push @bledy, 'OAI-PMH:AutoUpdateSets jest włączone' if preferencja('OAI-PMH:AutoUpdateSets');

my ($pola_fw) = $dbh->selectrow_array(
    q{SELECT COUNT(*) FROM marc_tag_structure
       WHERE frameworkcode = '' AND tagfield IN ('976','977','978','979')}
);
push @bledy, 'domyślny framework nie ma pól 976-979 (koha/framework.sql)' if $pola_fw != 4;

my %av = map { $_->[0] => 1 } @{
    $dbh->selectall_arrayref(
        q{SELECT authorised_value FROM authorised_values WHERE category = 'PK_INST'})
};
my @brak_av = sort grep { $_ ne $SIEC && !$av{$_} } keys %{ { map { $_ => 1 } values %$mapa } };
push @bledy, 'brak w PK_INST: ' . join( ' ', @brak_av ) . ' (koha/pk-inst.pl)' if @brak_av;

die "Koha nie jest gotowa do ładowania:\n" . join( '', map { "  - $_\n" } @bledy ) if @bledy;

my ($jest_tabela) = $dbh->selectrow_array(q{SHOW TABLES LIKE 'pk_stan'});
if ( !$jest_tabela && !$o{proba} ) {
    $dbh->do(<<'SQL');
CREATE TABLE pk_stan (
  bn_id        varchar(32) NOT NULL COMMENT '001 rekordu w PK',
  biblionumber int(11)     NOT NULL,
  suma         char(32)    NOT NULL COMMENT 'MD5 rekordu dla Koha bez 005',
  instytucje   text        NOT NULL COMMENT 'kody z 976, rozdzielone |',
  stan         varchar(40) DEFAULT NULL COMMENT '977$a; NULL: rekord jest w pliku',
  przebieg     date        NOT NULL COMMENT 'data zrzutu, z którego pochodzi stan',
  PRIMARY KEY (bn_id),
  UNIQUE KEY pk_stan_biblionumber (biblionumber),
  CONSTRAINT pk_stan_biblio_fk FOREIGN KEY (biblionumber)
    REFERENCES biblio (biblionumber) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
SQL
    $jest_tabela = 1;
}

my ($w_biblio) = $dbh->selectrow_array('SELECT COUNT(*) FROM biblio');
my ( $w_stan, @przebiegi ) = (0);
if ($jest_tabela) {
    ($w_stan) = $dbh->selectrow_array('SELECT COUNT(*) FROM pk_stan');
    @przebiegi = @{ $dbh->selectcol_arrayref('SELECT DISTINCT przebieg FROM pk_stan') };
}
die "W Koha są rekordy spoza pk_stan (biblio: $w_biblio, pk_stan: $w_stan).\n"
  . "Pierwsze ładowanie wymaga pustego katalogu (koha/wyczysc-rekordy.sql).\n"
  if $w_biblio != $w_stan && !$o{proba};
die "pk_stan pochodzi z innego zrzutu (@przebiegi); wznowienie musi użyć tego samego\n"
  if grep { $_ ne $data } @przebiegi;

my %jest;
if ($w_stan) {
    my $sth = $dbh->prepare('SELECT bn_id FROM pk_stan');
    $sth->execute;
    while ( my ($id) = $sth->fetchrow_array ) { $jest{$id} = 1 }
}

pisz("Zrzut: $plik");
pisz( "Procesy: $o{procesy}, partia: $o{partia}"
      . ( $o{limit} ? ", limit: $o{limit}" : '' )
      . ( $o{proba} ? ', PRÓBA bez zapisu' : '' ) );
pisz( 'Wyszukiwarka: ' . preferencja('SearchEngine') );
pisz("Wznowienie: $w_stan rekordów już w Koha zostanie pominiętych") if $w_stan;

# --- procesy ładujące -------------------------------------------------------

my $tmp = tempdir( CLEANUP => 1 );
my @dzieci;
for my $nr ( 1 .. $o{procesy} ) {
    pipe( my $czyt, my $pisz ) or die "pipe: $!\n";
    my $pid = fork // die "fork: $!\n";
    if ( !$pid ) {
        close $pisz;
        close $_->{pisz} for @dzieci;
        my $kod = eval { laduj( $nr, $czyt ); 0 } // do { print STDERR "[$nr] PRZERWANY: $@"; 1 };
        STDOUT->flush;
        STDERR->flush;
        POSIX::_exit($kod);
    }
    close $czyt;
    binmode $pisz;
    push @dzieci, { nr => $nr, pid => $pid, pisz => $pisz };
}

sub laduj ( $nr, $we ) {
    binmode $we;
    my $schema = Koha::Database->schema;
    my $dbh    = C4::Context->dbh;    # po fork DBIx::Class łączy się od nowa
    my $wstaw  = $dbh->prepare(
        'INSERT INTO pk_stan (bn_id, biblionumber, suma, instytucje, przebieg) VALUES (?, ?, ?, ?, ?)');
    my %ile = map { $_ => 0 } qw( dodane odrzucone pominiete bledy nieznane );
    my @partia;

    my $dodaj = sub ($p) {
        my $rek = MARC::Record->new_from_usmarc( $p->{iso} );
        if ( my @w = $rek->warnings ) { die "MARC::Record: @w\n" }
        my ($bn) = AddBiblio( $rek, '', { skip_record_index => 1, disable_autolink => 1 } );
        die "AddBiblio nie dodał rekordu\n" unless $bn;
        $wstaw->execute( $p->{id}, $bn, $p->{suma}, $p->{inst}, $data );
    };

    my $zapisz = sub {
        return unless @partia;
        if ( $o{proba} ) {
            for my $p (@partia) {
                my $rek = MARC::Record->new_from_usmarc( $p->{iso} );
                if   ( my @w = $rek->warnings ) { $ile{bledy}++; say STDERR "BŁĄD $p->{id}: MARC::Record: @w" }
                else                            { $ile{dodane}++ }
            }
            @partia = ();
            return;
        }
        my $ok = eval {
            $schema->txn_begin;
            $dodaj->($_) for @partia;
            $schema->txn_commit;
            1;
        };
        if ($ok) {
            $ile{dodane} += @partia;
        }
        else {
            # Błąd w partii: wycofanie i ponowienie rekord po rekordzie
            eval { $schema->txn_rollback };
            for my $p (@partia) {
                my $ok1 = eval { $schema->txn_begin; $dodaj->($p); $schema->txn_commit; 1 };
                if ($ok1) { $ile{dodane}++; next }
                my $e = $@ =~ s/\s+\z//r;
                eval { $schema->txn_rollback };
                $ile{bledy}++;
                say STDERR "BŁĄD $p->{id}: $e";
            }
        }
        @partia = ();
    };

    local $/ = "\x1D";
    while ( my $r = <$we> ) {
        my ( $pola, $przyczyna, $szcz ) = rozbierz($r);
        if ( !$pola ) {
            $ile{odrzucone}++;
            say STDERR 'ODRZUCONY ', id_awaryjny($r), ": $przyczyna", ( length $szcz ? " ($szcz)" : '' );
            next;
        }
        my $id = pole( $pola, '001' );
        if ( $jest{$id} ) { $ile{pominiete}++; next }

        my ( $nowe, $nieznane ) = pola_koha( $pola, $mapa, $data );
        if (@$nieznane) {
            $ile{nieznane}++;
            say STDERR "NIEZNANY PRZYROSTEK $id: @$nieznane";
        }
        push @partia, {
            id   => $id,
            iso  => zloz( $r, $nowe ),
            suma => suma_koha( $r, $nowe ),
            inst => instytucje_976($nowe),
        };
        $zapisz->() if @partia >= $o{partia};
    }
    $zapisz->();

    open my $f, '>', "$tmp/$nr" or die "$tmp/$nr: $!\n";
    print {$f} map { "$_\t$ile{$_}\n" } sort keys %ile;
    close $f or die "$tmp/$nr: $!\n";
}

# --- czytanie zrzutu --------------------------------------------------------

my ( $we, $zstd );
if ( $plik =~ /\.zst\z/ ) { $zstd = open $we, '-|', 'zstd', '-dcq', $plik or die "zstd: $!\n" }
else                      { open $we, '<', $plik or die "$plik: $!\n" }
binmode $we;

my ( $n, $ostatnio ) = ( 0, time );
{
    local $/ = "\x1D";
    local $SIG{PIPE} = sub { die "Proces ładujący zakończył się przedwcześnie\n" };
    while ( my $r = <$we> ) {
        last if $o{limit} && $n >= $o{limit};
        print { $dzieci[ int( $n / 100 ) % @dzieci ]{pisz} } $r;
        $n++;
        if ( time - $ostatnio >= 60 ) {
            $ostatnio = time;
            pisz( sprintf 'przekazane: %d (%.0f rek./s)', $n, $n / ( time - $start ) );
        }
    }
}
close $_->{pisz} for @dzieci;
# Przy limicie zstd nie doszedł do końca: zatrzymanie, zanim zgłosi zerwany potok
kill 'TERM', $zstd if $o{limit} && $zstd;
close $we;

my $porazka = 0;
for my $d (@dzieci) {
    waitpid $d->{pid}, 0;
    if ($?) { $porazka = 1; pisz("Proces $d->{nr} zakończył się błędem ($?)") }
}

my %suma;
for my $d (@dzieci) {
    open my $f, '<', "$tmp/$d->{nr}" or next;
    while (<$f>) { chomp; my ( $k, $v ) = split /\t/; $suma{$k} += $v }
}

my $czas = time - $start;
pisz(
    sprintf 'Koniec: przeczytane %d, ' . ( $o{proba} ? 'gotowe do dodania' : 'dodane' ) . ' %d, pominięte (już w Koha) %d, odrzucone %d, '
      . 'błędy %d, z nieznanym przyrostkiem %d; %.0f s (%.0f rek./s)',
    $n, map( { $suma{$_} // 0 } qw( dodane pominiete odrzucone bledy nieznane ) ), $czas,
    ( $suma{dodane} // 0 ) / ( $czas || 1 )
);
pisz('Następny krok: sudo koha-elasticsearch --rebuild -d -p 8 katalog') unless $o{proba};
exit( $porazka || $suma{bledy} ? 1 : 0 );

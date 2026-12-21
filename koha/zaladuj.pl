#!/usr/bin/perl

# zaladuj.pl - pierwsze załadowanie rekordów z PK do Koha.
#
#   sudo koha-shell katalog -c "perl $PWD/koha/zaladuj.pl [opcje]" 2>&1 | tee zaladuj.log
#
# Procesy ładujące czytają zrzut (także spakowany zstd) każdy osobno
# i biorą co N-ty rekord. Każdy proces buduje rekord dla Koha (bez 852, z 975, 976
# i 979) i dodaje go przez AddBiblio bez indeksowania, partiami: rekordy
# partii i ich wiersze w pk_stan zapisują się w jednej transakcji. Po
# przerwaniu kolejne uruchomienie pomija rekordy, które są już w pk_stan.
# Indeks Elasticsearch przebudowuje się na końcu osobno.

use v5.36;

use FindBin;
use Getopt::Long;
use File::Temp  qw( tempdir );
use Time::HiRes qw( time );

use C4::Context;
use C4::Biblio qw( AddBiblio );
use Koha::Database;
use MARC::Record;

require "$FindBin::RealBin/../pk-book-daily-acq.pl";
require "$FindBin::RealBin/wspolne.pl";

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

$| = 1;    # postęp od razu w dzienniku, także przez potok do tee

my $start = time;

# --- dane wejściowe ---------------------------------------------------------

our $WYNIKI;
my $data = data_przebiegu( $o{data} );
my $plik = plik_zrzutu($data);
my $mapa = wczytaj_mape("$WYNIKI/$data/instytucje.tsv");

# --- kontrola Koha ----------------------------------------------------------

my $dbh = C4::Context->dbh;

my @bledy = bledy_koha($dbh);
my %av      = kody_pk_inst($dbh);
my @brak_av = grep { !$av{$_} } instytucje_mapy($mapa);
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
  dodano       date        DEFAULT NULL COMMENT '978$a; NULL: rekord z pierwszego załadowania',
  nabycia      text        DEFAULT NULL COMMENT 'daty nabycia (976$d): kod=RRRR-MM-DD, rozdzielone |',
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
#
# Każdy proces czyta cały zrzut sam (własne zstd) i bierze co N-ty rekord.
# Wspólny proces czytający blokował się na zapełnionym potoku procesu, który
# akurat zapisywał partię, a pozostałe czekały bezczynnie.

my $tmp = tempdir( CLEANUP => 1 );

sub laduj ($nr) {
    my $schema = Koha::Database->schema;
    my $dbh    = C4::Context->dbh;    # po fork DBIx::Class łączy się od nowa
    my $wstaw  = $dbh->prepare(
        'INSERT INTO pk_stan (bn_id, biblionumber, suma, instytucje, przebieg) VALUES (?, ?, ?, ?, ?)');
    my %ile = map { $_ => 0 } qw( przeczytane dodane odrzucone pominiete bledy nieznane );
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
        }
        elsif (
            eval {
                $schema->txn_begin;
                $dodaj->($_) for @partia;
                $schema->txn_commit;
                1;
            }
          )
        {
            $ile{dodane} += @partia;
        }
        else {
            # Błąd w partii: wycofanie i ponowienie rekord po rekordzie
            eval { $schema->txn_rollback };
            for my $p (@partia) {
                my $ok = eval { $schema->txn_begin; $dodaj->($p); $schema->txn_commit; 1 };
                if ($ok) { $ile{dodane}++; next }
                my $e = $@ =~ s/\s+\z//r;
                eval { $schema->txn_rollback };
                $ile{bledy}++;
                say STDERR "BŁĄD $p->{id}: $e";
            }
        }
        @partia = ();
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
    zapisz_licznik( "$tmp/licznik.$nr", \%ile );

    # Przy limicie zstd nie doszedł do końca: zatrzymanie, zanim zgłosi zerwany potok
    kill 'TERM', $zstd if $o{limit} && $zstd;
    close $we;
}

# --- oczekiwanie i postęp ---------------------------------------------------

my $porazka = uruchom_procesy(
    $o{procesy},
    \&laduj,
    sub {
        my $s = liczniki( $tmp, $o{procesy} );
        pisz( sprintf 'postęp: przeczytane %d, %s %d (%.0f rek./s)',
            $s->{przeczytane} // 0, $o{proba} ? 'gotowe' : 'dodane', $s->{dodane} // 0,
            ( $s->{dodane} // 0 ) / ( time - $start ) );
    }
);

my $suma = liczniki( $tmp, $o{procesy} );
my $czas = time - $start;
pisz(
    sprintf 'Koniec: przeczytane %d, ' . ( $o{proba} ? 'gotowe do dodania' : 'dodane' )
      . ' %d, pominięte (już w Koha) %d, odrzucone %d, błędy %d, z nieznanym przyrostkiem %d; %.0f s (%.0f rek./s)',
    map( { $suma->{$_} // 0 } qw( przeczytane dodane pominiete odrzucone bledy nieznane ) ), $czas,
    ( $suma->{dodane} // 0 ) / ( $czas || 1 )
);
pisz('Następny krok: sudo koha-elasticsearch --rebuild -d -b -p 8 katalog') unless $o{proba};
exit( $porazka || $suma->{bledy} ? 1 : 0 );

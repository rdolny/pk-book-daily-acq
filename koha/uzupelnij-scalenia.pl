#!/usr/bin/perl

# uzupelnij-scalenia.pl - uzupełnia 977$s w rekordach oznaczonych jako
# usunięte w BN przed wprowadzeniem wykrywania scaleń.
#
#   sudo koha-shell katalog -c "perl $PWD/koha/uzupelnij-scalenia.pl --stary RRRR-MM-DD --nowy RRRR-MM-DD [--proba]"
#
# Bierze rekordy z pk_stan o stanie "usunięty w BN" i dacie przebiegu
# --nowy, których 977 nie ma $s. Identyfikatory z ich 852 w zrzucie
# --stary (w którym jeszcze były) szuka w zrzucie --nowy, tak jak robi to
# koha/aktualizuj.pl (funkcja scalenia), i dopisuje $s do pola 977.
# Oba zrzuty muszą jeszcze być w dane/.

use v5.36;

use Encode qw( decode_utf8 );
use FindBin;
use Fcntl qw( :flock );
use Getopt::Long;

use C4::Context;
use C4::Biblio qw( ModBiblio );
use Koha::Biblios;
use Koha::Database;

require "$FindBin::RealBin/../pk-book-daily-acq.pl";
require "$FindBin::RealBin/wspolne.pl";
our ( $WYNIKI, $USUNIETY );

my %o;
GetOptions( \%o, 'stary=s', 'nowy=s', 'proba' ) && !@ARGV && $o{stary} && $o{nowy}
  or die "Użycie: perl koha/uzupelnij-scalenia.pl --stary RRRR-MM-DD --nowy RRRR-MM-DD [--proba]\n";
$| = 1;

my $stary = plik_zrzutu( data_przebiegu( $o{stary} ) );
my $nowy  = plik_zrzutu( data_przebiegu( $o{nowy} ) );
die "--stary musi być wcześniejszy niż --nowy\n" unless $o{stary} lt $o{nowy};

open my $blokada, '<', "$WYNIKI/.lock" or die "$WYNIKI/.lock: $!\n";
flock $blokada, LOCK_EX | LOCK_NB
  or die "Trwa przetwarzanie zrzutu albo aktualizacja ($WYNIKI/.lock)\n";

my $dbh = C4::Context->dbh;
my $sth = $dbh->prepare('SELECT bn_id, biblionumber FROM pk_stan WHERE stan = ? AND przebieg = ? ORDER BY bn_id');
$sth->execute( decode_utf8($USUNIETY), $o{nowy} );
my %bn;
while ( my ( $id, $nr ) = $sth->fetchrow_array ) { $bn{$id} = $nr }

# Tylko rekordy, których 977 nie ma jeszcze $s
my @ids;
for my $id ( sort keys %bn ) {
    my $biblio = Koha::Biblios->find( $bn{$id} ) or next;
    my $f977   = $biblio->metadata->record->field('977') or next;
    push @ids, $id unless defined $f977->subfield('s');
}
pisz( "Usunięte w BN z przebiegu $o{nowy}: " . keys(%bn) . ', bez 977$s: ' . @ids );
exit 0 unless @ids;

pisz("Scalenia: $stary -> $nowy");
my $wynik = scalenia( $stary, $nowy, \@ids );

my $schema = Koha::Database->schema;
my ( $uzup, $bez, $bledy, @nry ) = ( 0, 0, 0 );
for my $id (@ids) {
    my ( $z_kim, $opis ) = @{ $wynik->{$id} };
    if ( !defined $z_kim ) { $bez++; pisz("$id: bez scalenia ($opis)"); next }
    if ( $o{proba} ) { $uzup++; pisz("$id: scalony z $z_kim ($opis)"); next }
    my $ok = eval {
        $schema->txn_begin;
        my $biblio = Koha::Biblios->find( $bn{$id} ) or die "brak biblionumber $bn{$id}\n";
        my $rek    = $biblio->metadata->record;
        my $f977   = $rek->field('977') or die "rekord nie ma 977\n";
        $f977->add_subfields( s => $z_kim );
        ModBiblio( $rek, $bn{$id}, $biblio->frameworkcode, { skip_record_index => 1, disable_autolink => 1 } )
          or die "ModBiblio nie zmienił rekordu\n";
        $schema->txn_commit;
        1;
    };
    if ($ok) {
        $uzup++;
        push @nry, $bn{$id};
        pisz("$id: scalony z $z_kim ($opis)");
    }
    else {
        my $e = $@ =~ s/\s+\z//r;
        eval { $schema->txn_rollback };
        $bledy++;
        say STDERR "BŁĄD $id: $e";
    }
}

my $bledy_indeksu = preferencja('SearchEngine') eq 'Elasticsearch' ? indeksuj_rekordy( \@nry ) : 0;
pisz( sprintf 'Koniec%s: uzupełnione 977$s %d, bez scalenia %d, błędy %d, błędy indeksu %d',
    $o{proba} ? ' (PRÓBA, nic nie zapisano)' : '', $uzup, $bez, $bledy, $bledy_indeksu );
exit( $bledy || $bledy_indeksu ? 1 : 0 );

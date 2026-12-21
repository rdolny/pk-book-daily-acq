#!/usr/bin/perl

# odswiez-mapowania.pl - dodaje do istniejącego indeksu Elasticsearch pola,
# które doszły w mapowaniach (po koha/reset-mapowan.pl), bez przebudowy.
#
#   sudo koha-shell katalog -c "perl /ścieżka/do/koha/odswiez-mapowania.pl"
#
# Wystarcza tylko dla nowych pól, których nie ma jeszcze żaden rekord. Po
# zmianie istniejącego pola potrzebna jest przebudowa (koha-elasticsearch).

use v5.36;

use Koha::SearchEngine::Elasticsearch::Indexer;

my $indekser = Koha::SearchEngine::Elasticsearch::Indexer->new( { index => 'biblios' } );
die "Nie ma indeksu biblios\n" unless $indekser->index_exists;
$indekser->update_mappings;    # przy błędzie rzuca wyjątek
say 'Mapowania indeksu ', $indekser->index_name, ' są aktualne';

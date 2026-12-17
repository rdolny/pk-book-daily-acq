#!/usr/bin/perl

# sprawdz-fasety.pl - sprawdza indeks Elasticsearch po załadowaniu rekordów:
# liczbę dokumentów, kolejność faset i najczęstsze wartości faset projektu
# (z etykietami PK_INST), a także pola 975/976/979 w przykładowym rekordzie.
#
#   sudo koha-shell katalog -c "perl $PWD/koha/sprawdz-fasety.pl"

use v5.36;
use utf8;
binmode STDOUT, ':encoding(UTF-8)';

use C4::Context;
use Koha::AuthorisedValues;
use Koha::Biblios;
use Koha::SearchEngine::Elasticsearch;

my $es    = Koha::SearchEngine::Elasticsearch->new( { index => 'biblios' } );
my $klien = $es->get_elasticsearch;
my $ind   = $es->index_name;

my $biblio = Koha::Biblios->search->count;
my $dok    = $klien->count( index => $ind )->{count};
say "Indeks $ind: $dok dokumentów, w tabeli biblio: $biblio", $dok == $biblio ? ' (zgodne)' : ' (NIEZGODNE)';
brakujace() if $dok != $biblio;

say "\nFasety w kolejności wyświetlania:";
say sprintf '  %3d  %-22s %-35s %s', $_->facet_order, $_->name, $_->label, $_->authorised_value_category // ''
  for $es->get_facet_fields;

my %etykieta = map { $_->authorised_value => $_->lib }
  Koha::AuthorisedValues->search( { category => 'PK_INST' } )->as_list;

my @pola = qw( pk-instytucja code-institution pk-stan pk-data-stanu pk-dodano pk-utworzono pk-rok-utworzenia );
my $odp  = $klien->search(
    index => $ind,
    body  => {
        size         => 0,
        aggregations => {
            ( map { ( $_ => { terms => { field => "${_}__facet", size => 12 } } ) } @pola ),
            ( map { ( "bez $_" => { missing => { field => "${_}__facet" } } ) } @pola ),
        },
    },
);
my $agg = $odp->{aggregations};

my $ukosnik = $klien->count(
    index => $ind,
    body  => { query => { wildcard => { 'code-institution__facet' => '*/*' } } },
)->{count};
say "\ncode-institution z ukośnikiem: $ukosnik rekordów";
for my $p (@pola) {
    my $a = $agg->{$p};
    say "\n$p: rekordów bez wartości $agg->{\"bez $p\"}{doc_count}, pozostałe wartości poza listą $a->{sum_other_doc_count}";
    for my $k ( @{ $a->{buckets} } ) {
        my $e = $p eq 'pk-instytucja' ? '  ' . ( $etykieta{ $k->{key} } // 'BRAK ETYKIETY' ) : '';
        say sprintf '  %9d  %s%s', $k->{doc_count}, $k->{key}, $e;
    }
}

say "\nPrzykładowe rekordy (pola 040, 975, 976, 979):";
for my $b ( Koha::Biblios->search( {}, { order_by => 'biblionumber', rows => 3 } )->as_list ) {
    my $r = $b->metadata->record;
    say '  biblionumber ', $b->biblionumber, ', 001 ', ( $r->field('001') ? $r->field('001')->data : '-' );
    say '    ', $_->as_formatted for $r->field( '040', '975', '976', '979' );
}

# Porównuje identyfikatory dokumentów w indeksie z biblionumber w bazie
# i wypisuje różnice (przewija cały indeks, bez treści dokumentów).
sub brakujace {
    my %w_indeksie;
    my $przewin = $klien->scroll_helper(
        index   => $ind,
        size    => 10000,
        _source => 0,
        body    => { sort => ['_doc'] },
    );
    while ( my $d = $przewin->next ) { $w_indeksie{ $d->{_id} } = 1 }

    my $sth = C4::Context->dbh->prepare('SELECT b.biblionumber, s.bn_id FROM biblio b LEFT JOIN pk_stan s USING (biblionumber)');
    $sth->execute;
    while ( my ( $nr, $id ) = $sth->fetchrow_array ) {
        say "  brak w indeksie: biblionumber $nr, 001 ", $id // '?' unless delete $w_indeksie{$nr};
    }
    say "  w indeksie, brak w bazie: $_" for sort { $a <=> $b } keys %w_indeksie;
}

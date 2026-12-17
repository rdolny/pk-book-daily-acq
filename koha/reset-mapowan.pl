#!/usr/bin/perl

# reset-mapowan.pl - wczytuje mapowania Elasticsearch z pliku wskazanego
# w koha-conf.xml (elasticsearch_index_mappings) do bazy Koha. Zastępuje
# całą konfigurację wyszukiwania ustawioną w interfejsie Koha.
#
#   sudo koha-shell katalog -c "perl /ścieżka/do/koha/reset-mapowan.pl"
#
# Osobny plik zamiast perl -e: koha-shell owija polecenie w apostrofy,
# więc apostrofy w poleceniu psują cytowanie.

use v5.36;

use C4::Context;
use Koha::SearchEngine::Elasticsearch;
use Koha::SearchFields;

my $plik = C4::Context->config('elasticsearch_index_mappings')
  or die "koha-conf.xml nie wskazuje pliku elasticsearch_index_mappings\n";
say "Plik mapowań: $plik";

Koha::SearchEngine::Elasticsearch->reset_elasticsearch_mappings;

my @pk = map { $_->name } Koha::SearchFields->search( { name => { -like => 'pk-%' } } )->as_list;
say 'Pola pk-* w bazie: ', scalar @pk, ' (', join( ', ', sort @pk ), ')';
die "Brak pól pk-*: czy plik mapowań to wynik koha/scal-mapowania.pl?\n" unless @pk;

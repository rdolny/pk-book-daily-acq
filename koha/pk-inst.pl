#!/usr/bin/perl

# pk-inst.pl - SQL zakładający kategorię wartości autoryzowanych PK_INST
# i wartości dla instytucji z pliku instytucje.tsv.
#
#   perl koha/pk-inst.pl wyniki/RRRR-MM-DD/instytucje.tsv | sudo koha-mysql katalog
#
# Opis bibliotekarski i opis OPAC dostają na początek kod instytucji.
# INSERT IGNORE nie zmienia wartości, które już są (ani ich opisów), więc
# skrypt można uruchamiać wielokrotnie. Strefa sieciowa nie jest instytucją.

use v5.36;

my $SIEC = '48OMNIS_NETWORK';

my $plik = shift or die "Użycie: $0 instytucje.tsv\n";
open my $f, '<', $plik or die "$plik: $!\n";
my $naglowek = <$f>;
die "$plik: nieoczekiwany nagłówek\n" unless $naglowek =~ /^przyrostek\tinstytucja\t/;

my %kody;
while (<$f>) {
    chomp;
    my ( undef, $kod ) = split /\t/;
    next if !defined $kod || $kod eq $SIEC;
    die "$plik: niedozwolony kod instytucji: $kod\n" unless $kod =~ /\A[A-Z0-9_]{1,80}\z/;
    $kody{$kod} = 1;
}
die "$plik: brak instytucji\n" unless %kody;

say "-- Wygenerowane przez pk-book-daily-acq/koha/pk-inst.pl z $plik";
say "START TRANSACTION;";
say "INSERT IGNORE INTO authorised_value_categories (category_name) VALUES ('PK_INST');";
say "INSERT IGNORE INTO authorised_values (category, authorised_value, lib, lib_opac) VALUES";
say join ",\n", map { "    ('PK_INST', '$_', '$_', '$_')" } sort keys %kody;
say ";";
say "COMMIT;";

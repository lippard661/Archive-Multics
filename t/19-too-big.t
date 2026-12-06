use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use Cwd qw(abs_path getcwd);
use lib "$FindBin::Bin/../lib";
use Archive::Multics;

# Data larger than a segment is reported as too large, not as a bad bit
# count (2026-12-06: archive a LOGS *log.202611 on 186 MB web logs).

my $max = Archive::Multics::MAX_BITS() / 9;          # 1,044,480 characters
my $ar = Archive::Multics->new;
ok $ar->append_component(fits => 'x' x $max), 'exactly one segment of characters fits';
ok !$ar->append_component(big => 'x' x ($max + 1)), 'one character more does not';
is $ar->error_code, 'too_big', '... too_big';
like $ar->error, qr/It is 1044481 characters; a component holds at most 1044480 \(one segment\)/, '... says so';
unlike $ar->error, qr/Bit count/, '... and does not mention a bit count';

my $ROOT = abs_path("$FindBin::Bin/..");
my $old = getcwd();
my $dir = abs_path(tempdir(CLEANUP => 1));
chdir $dir or die;
my $CMD = qq{"$^X" "-I$ROOT/lib" "$ROOT/bin/archive"};
{ open my $fh, '>:raw', 'access.log.202611' or die; print $fh 'y' x ($max + 1); close $fh }
{ open my $fh, '>:raw', 'huge.log.202611' or die; seek $fh, 3_000_000, 0; print $fh 'z'; close $fh }
my $out = qx{$CMD a LOGS access.log.202611 huge.log.202611 2>&1};
like $out, qr/It is 1044481 characters; a component holds at most 1044480 \(one segment\)\. Could not append \S*access\.log\.202611/,
    'command: a file one character too large';
like $out, qr/huge\.log\.202611 is 3000001 octets; a component holds at most 1044480 characters/,
    'command: a far larger file, refused without reading it';
unlike $out, qr/Bit count/, '... no bit count in either message';
chdir $old;
done_testing;

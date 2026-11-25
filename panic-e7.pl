#!/usr/bin/perl
# panic-e7.pl: E7, the sboot passes in 4.9's /proc/last_kmsg (design r8 A10.1, A9.3, A10.3 row 1a).
# Reads a saved last_kmsg file and prints only extracted fields, never a raw line.
#
#   panic-e7.pl baseline <last_kmsg>              -> "c0=<n>" (exit 0) or "c0=unparseable" (exit 1):
#       the check_rcnt CURRENT value of the last sboot pass in the file (A9.3 E7 baseline)
#   panic-e7.pl window <last_kmsg> <id> <c0|->    -> key=value lines, exit 0:
#       w1=pass|missing|duplicate     exactly one framed marker "<13>[ s.us] [C: task:pid] rt-boundary
#                                     <id>" and no other line holding "rt-boundary <id>"
#       w4=pass|fail                  the window (marker line to EOF) has no NUL, ends in a newline
#                                     and is shorter than 1 MiB
#       w2=pass|fail|na               after the marker: kernel-format lines (and blank or
#                                     continuation lines), then from the first sboot line no
#                                     kernel-format line
#       w3=pass|incomplete-last|none|na   passes split at sboot timestamp restarts; each holds
#                                     exactly one check_reset_reason: and ends in "BOOTING TIME :";
#                                     an incomplete pass before the last counts as a pass
#       w5=pass|fail|unparseable|na   every pass: update_rcnt only "no reset for update rstcnt",
#                                     check_rcnt CURRENT = c0
#       passes=<n>  classes=<c1,c2,...>  pattern=two-pass|entry-mrst-normal|other|none
#       pass<i>=<class> rst=<hex> inf2=<hex> inf3=<hex> mode=<n|skip|-> recset=<0|1>
#               pwron=<tag|-> rcnt=<ok|other|none> current=<n|->
#       entry=<n>  (complete passes with "setting REBOOT_MODE to 4": recovery-mode entries, row 1a)
#       mode4_partial=<n>  (incomplete passes with "setting REBOOT_MODE to 4": mixed, row 1a)
#       handoff_only=<0|1>  (at least one pass, and every pass is a handoff pass: see below)
# Classes (fields of the check_reset_reason, s5p_check_reboot_mode, mach_board_main and
# PMIC_PWRONSRC lines of the pass), (fix1, finding 8) for COMPLETE passes only: exactly one
# check_reset_reason: and "BOOTING TIME :" last. entry = RST 20000000, INF3 12345674, setting
# REBOOT_MODE to 4, recovery set!; normal-swreset = RST 20000000, INF2 12345678, INF3 12345670,
# setting REBOOT_MODE to 0, no recovery set!; mrst = PMIC_PWRONSRC MRST with recovery set!; other =
# any other complete pass; incomplete = a pass without its single check_reset_reason: or without
# its BOOTING TIME (an extra reset; never one of the classes above).
# Handoff pass (A10.3 row 1a, carried to this review): the --reboot-first handoff's reboot-system on
# 4.9 is an orderly SWRESET with INFORM3 0x12345670 (RE doc section 2): a complete pass with RST
# 20000000, INF3 12345670, setting REBOOT_MODE to 0, no recovery set!, any INF2. Every
# normal-swreset pass is a handoff pass; an entry pass is not. [inf: no retained last_kmsg holds a
# 4.9 reboot-system pass; r13's shim bounce, the only retained pass of this shape, has exactly
# these fields, with INF2 12345678]
use strict; use warnings;

my $mode = shift // ''; my $file = shift // '';
open(my $fh, '<:raw', $file) or do { print $mode eq 'baseline' ? "c0=unparseable\n" : "w1=missing\nerror=unreadable\n"; exit($mode eq 'baseline' ? 1 : 0) };
my $data = do { local $/; <$fh> }; close $fh;

my $KERN = qr/^(?:<[0-9]+>)?\[ *[0-9]+\.[0-9]{6}\]/;
my $SBOOT = qr/^\[[0-9]+: *([0-9]+)\.([ 0-9]{3})\]/;

sub lines_of { my @l = split /\n/, $_[0], -1; pop @l if @l && $l[-1] eq ''; s/\r\z// for @l; return @l; }
sub hexv { my $v = shift; return undef unless defined $v && $v =~ /^[0-9a-fA-F]+$/; return hex($v); }

# passes over a list of lines: [ { lines => [...], ... } ]; a kernel-format line ends a region
sub passes_of {
	my @p; my $cur; my $prev;
	for my $l (@_) {
		if ($l =~ $SBOOT) {
			my ($s, $ms) = ($1, $2); $ms =~ s/ //g; $ms = 0 if $ms eq '';
			my $t = $s * 1000 + $ms;
			if (!$cur || (defined $prev && $t < $prev)) { $cur = { lines => [] }; push @p, $cur; }
			$prev = $t; push @{$cur->{lines}}, $l;
		} elsif ($l =~ $KERN) { $cur = undef; $prev = undef; }
		elsif ($cur) { push @{$cur->{lines}}, $l; }
	}
	for my $p (@p) {
		my %f = (crr => 0, rst => undef, inf2 => undef, inf3 => undef, mode => '-', recset => 0,
			 pwron => '-', rcnt_n => 0, rcnt_bad => 0, cur => [], complete => 0);
		my @nb = grep { /\S/ } @{$p->{lines}};
		$f{complete} = 1 if @nb && $nb[-1] =~ /BOOTING TIME :/;
		for my $l (@{$p->{lines}}) {
			next unless $l =~ $SBOOT;
			(my $b = $l) =~ s/$SBOOT\s*//;
			if ($b =~ /^check_reset_reason:/) {
				$f{crr}++;
				if ($f{crr} == 1) {
					$f{inf2} = $1 if $b =~ /INF2:\s*([0-9a-fA-F]+)/;
					$f{inf3} = $1 if $b =~ /INF3:\s*([0-9a-fA-F]+)/;
					$f{rst} = $1 if $b =~ /RST:\s*([0-9a-fA-F]+)/;
				}
			} elsif ($b =~ /^s5p_check_reboot_mode:/) {
				if ($b =~ /setting REBOOT_MODE to ([0-9]+)/) { $f{mode} = $1 } elsif ($b =~ /\bskip\b/) { $f{mode} = 'skip' }
			} elsif ($b =~ /^mach_board_main: recovery set!/) { $f{recset} = 1 }
			elsif ($b =~ /^PMIC_PWRONSRC\s*=\s*0x[0-9a-fA-F]+\s*(\S*)/) { $f{pwron} = $1 eq '' ? '-' : $1 }
			elsif ($b =~ /^update_rcnt:\s*(.*?)\s*$/) { $f{rcnt_n}++; $f{rcnt_bad}++ unless $1 eq 'no reset for update rstcnt' }
			elsif ($b =~ /^check_rcnt:\s*CURRENT:\s*(\S*)/) { push @{$f{cur}}, $1 }
		}
		my ($rst, $i2, $i3) = (hexv($f{rst}), hexv($f{inf2}), hexv($f{inf3}));
		my $sw = defined $rst && $rst == 0x20000000;
		my $whole = $f{complete} && $f{crr} == 1;	# (fix1, finding 8) a class needs the whole pass
		my $c = 'other';
		if (!$whole) { $c = 'incomplete' }
		elsif ($sw && defined $i3 && $i3 == 0x12345674 && $f{mode} eq '4' && $f{recset}) { $c = 'entry' }
		elsif ($sw && defined $i2 && $i2 == 0x12345678 && defined $i3 && $i3 == 0x12345670 && $f{mode} eq '0' && !$f{recset}) { $c = 'normal-swreset' }
		elsif ($f{pwron} eq 'MRST' && $f{recset}) { $c = 'mrst' }
		$f{class} = $c;
		$f{handoff} = ($whole && $sw && defined $i3 && $i3 == 0x12345670 && $f{mode} eq '0' && !$f{recset}) ? 1 : 0;
		$p->{f} = \%f;
	}
	return @p;
}

if ($mode eq 'baseline') {
	my @p = passes_of(lines_of($data));
	my $f = @p ? $p[-1]{f} : undef;
	if ($f && @{$f->{cur}} == 1 && $f->{cur}[0] =~ /^[0-9]+$/) { print "c0=$f->{cur}[0]\n"; exit 0 }
	print "c0=unparseable\n"; exit 1;
}
$mode eq 'window' or die "usage: panic-e7.pl baseline <file> | window <file> <id> <c0>\n";
my $id = shift // ''; my $c0 = shift // '-';
$id =~ /^[A-Za-z0-9_]{1,64}$/ or do { print "w1=missing\nerror=bad id\n"; exit 0 };

# W1 over the whole file (lines split on \n; a final line without a newline counts too)
my @all = lines_of($data);
my $framed = qr/^<13>\[ *[0-9]+\.[0-9]{6}\] +\[[0-9]+: *[^\]]*\] rt-boundary \Q$id\E$/;
my ($nf, $nany, $at) = (0, 0, -1);
for my $i (0 .. $#all) {
	if ($all[$i] =~ $framed) { $nf++; $at = $i; }
	$nany++ if index($all[$i], "rt-boundary $id") >= 0;
}
if ($nf != 1 || $nany != 1) {
	print "w1=", ($nf == 0 && $nany == 0 ? 'missing' : $nf == 0 ? 'missing' : 'duplicate'), "\n";
	print "w2=na\nw3=na\nw4=na\nw5=na\npasses=0\nclasses=\npattern=none\nentry=0\nmode4_partial=0\nhandoff_only=0\n";
	exit 0;
}
print "w1=pass\n";
# the window: from the marker line to the end of the file, as bytes
my $off = 0;
{ my $k = 0; my $pos = 0; while ($k < $at) { $pos = index($data, "\n", $pos) + 1; $k++; } $off = $pos; }
my $win = substr($data, $off);
my $w4 = ($win !~ /\0/ && substr($data, -1) eq "\n" && length($win) < 1048576) ? 'pass' : 'fail';
print "w4=$w4\n";
my @w = lines_of($win); shift @w;	# after the marker
# W2
my ($seen_sboot, $w2) = (0, 'pass');
for my $l (@w) {
	if ($l =~ $SBOOT) { $seen_sboot = 1 }
	elsif ($l =~ $KERN && $seen_sboot) { $w2 = 'fail' }
}
print "w2=$w2\n";
# passes: only the lines from the first sboot line on
my @s; my $on = 0; for my $l (@w) { $on = 1 if $l =~ $SBOOT; push @s, $l if $on; }
my @p = passes_of(map { $_ =~ $KERN ? 'x' : $_ } @s);	# a kernel line inside the sboot region is not a region end here (W2 fails it)
@p = grep { @{$_->{lines}} } @p;
my $n = scalar @p;
my $w3 = $n == 0 ? 'none' : $p[-1]{f}{complete} && $p[-1]{f}{crr} == 1 ? 'pass' : 'incomplete-last';
print "w3=$w3\n";
# W5
my $w5 = 'pass';
if ($n == 0 || $c0 !~ /^[0-9]+$/) { $w5 = 'unparseable' }
else {
	my $bad = 0; my $miss = 0;
	for my $q (@p) { my $f = $q->{f};
		$bad = 1 if $f->{rcnt_bad} || grep { $_ ne $c0 } @{$f->{cur}};
		$miss = 1 if !$f->{rcnt_n} || !@{$f->{cur}};
	}
	$w5 = $bad ? 'fail' : $miss ? 'unparseable' : 'pass';
}
print "w5=$w5\n";
my @c = map { $_->{f}{class} } @p;
print "passes=$n\nclasses=", join(',', @c), "\n";
my $pat = 'other';
$pat = 'none' if $n == 0;
$pat = 'two-pass' if "@c" eq 'entry normal-swreset';
$pat = 'entry-mrst-normal' if "@c" eq 'entry mrst normal-swreset';
print "pattern=$pat\n";
my $i = 0;
for my $q (@p) { my $f = $q->{f}; $i++;
	printf "pass%d=%s rst=%s inf2=%s inf3=%s mode=%s recset=%d pwron=%s rcnt=%s current=%s complete=%d\n", $i, $f->{class},
		$f->{rst} // '-', $f->{inf2} // '-', $f->{inf3} // '-', $f->{mode}, $f->{recset}, $f->{pwron},
		(!$f->{rcnt_n} ? 'none' : $f->{rcnt_bad} ? 'other' : 'ok'), (@{$f->{cur}} == 1 ? $f->{cur}[0] : '-'), $f->{complete};
}
print "entry=", scalar(grep { $_->{f}{mode} eq '4' && $_->{f}{class} ne 'incomplete' } @p), "\n";
print "mode4_partial=", scalar(grep { $_->{f}{mode} eq '4' && $_->{f}{class} eq 'incomplete' } @p), "\n";
print "handoff_only=", ($n > 0 && !grep { !$_->{f}{handoff} } @p) ? 1 : 0, "\n";
exit 0;

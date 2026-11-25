#!/usr/bin/perl
# panic-score.pl <trial dir>: RETURNED and CAUSE of one panic-restart run (design r8 A10.2, A10.3).
# Offline: reads only files the run left in <trial dir>, prints the verdict lines and writes them to
# <trial dir>/panic/verdict.txt. Run again by hand after new evidence (row 1a's handoff last_kmsg).
#
# Inputs (each optional; a missing input is missing evidence, never a pass):
#   panic/facts.txt        run-trial.sh: step nonce reset t_disp boot0 request (refused|request)
#                          rtj_fail req_pending still_boot0 back t_back boot1 kernel1 e6 boot_after
#                          a93_pre c0 recovery_verified p0a_dir
#   panic/trial-facts.txt  panic-trial.sh: binding token e1_setup e1_pack e1_panic arm arm_errno
#                          arm_why arm_code t_arm fire<n> fire<n>_payload fire<n>_errno fire<n>_why
#                          t_write<n> t_press
#   panic/e7.txt           panic-e7.pl window on panic/last_kmsg-after.bin
#   panic/e7-handoff.txt   the same on panic/last_kmsg-handoff.bin (row 1a, after the fenced closure)
#   first-return-pmsg.bin  E2 (the trial's console zone as 4.9 reads it)
#   serial-ready.bin, serial-ready.at-stop.bin, panic/trial/binding.out   E1
#   panic/after-checks.txt and <p0a_dir>/panic/after-checks.txt   the A9.3 after-checks (P1, P4)
# Facts files are "key=value" lines; the last line of a key counts.
# Output: "RETURNED <PASS|FAIL|INCONCLUSIVE> (row <r>): <why>", "CAUSE <FAIL|INCONCLUSIVE>: <why>",
# and NOTE lines (SERIES STOP, PAUSE). CAUSE is FAIL whenever RETURNED is FAIL, else INCONCLUSIVE in
# this series (A10.2: no pre-bounce witness, the sboot counter's coverage not established).
use strict; use warnings;

my $D = shift or die "usage: panic-score.pl <trial dir>\n";
my $P = "$D/panic";
sub facts { my %h; open(my $f, '<', $_[0]) or return %h; while (<$f>) { s/\r?\n\z//; $h{$1} = $2 if /^([A-Za-z0-9_]+)=(.*)$/ } return %h; }
sub slurp { open(my $f, '<:raw', $_[0]) or return undef; local $/; my $d = <$f>; return $d; }
my %F = facts("$P/facts.txt");
my %T = facts("$P/trial-facts.txt");
my %E = facts("$P/e7.txt");
my %H = facts("$P/e7-handoff.txt");
my $step = $F{step} // '';
my $nonce = $F{nonce} // '';
my $tok = ($T{token} // '') =~ /^[0-9a-f]{16}$/ ? $T{token} : '';
my @note;

# ---- E2: accepted only with this boot's token -----------------------------------------------------
my @e2; my $e2acc = 0;
if (defined(my $d = slurp("$D/first-return-pmsg.bin"))) {
	@e2 = map { s/\r\z//r } split /\n/, $d;
	$e2acc = 1 if $tok ne '' && grep { /token \Q$tok\E\b/ } @e2;
}
my @e2a = $e2acc ? @e2 : ();
sub e2has { my $re = shift; return scalar grep { /$re/ } @e2a; }
my @series = grep { /trial panic reset: |panic-test: / } @e2a;
my $last_series = @series ? $series[-1] : '';
my $witness = $e2acc && $last_series =~ /trial panic reset: ordinary restart token \Q$tok\E$/ && !e2has(qr/Kernel panic/);
# ---- E1: the serial capture and the binding dmesg ----------------------------------------------------
my $e1 = '';
for my $f ("$D/serial-ready.bin", "$D/serial-ready.at-stop.bin", "$P/trial/binding.out") { my $d = slurp($f); $e1 .= $d if defined $d; }
my $e1panic = ($e1 =~ /Kernel panic/) ? 1 : 0;
# ---- E7 ------------------------------------------------------------------------------------------
my $e7have = ($E{w1} // '') ne '';
my $w14 = $e7have && $E{w1} eq 'pass' && ($E{w2} // '') eq 'pass' && ($E{w3} // '') eq 'pass' && ($E{w4} // '') eq 'pass';
my $w15 = $w14 && ($E{w5} // '') eq 'pass';
my $passes = $E{passes} // 0;
my $e7bad = $e7have && ($E{w1} eq 'pass') && (($passes >= 3) || ($E{w2} // '') eq 'fail' || ($E{w5} // '') eq 'fail');
my $e7two = $w14 && ($E{w5} // '') ne 'fail' && ($E{pattern} // '') eq 'two-pass';
# ---- the run's facts -------------------------------------------------------------------------------
my $tdisp = ($F{t_disp} // '') =~ /^[0-9]+$/ ? $F{t_disp} : undef;
my $back = ($F{back} // '') eq '1';
my $tback = ($F{t_back} // '') =~ /^[0-9]+$/ ? $F{t_back} : undef;
sub back_by { my $dl = shift; return $back && defined $tback && defined $dl && $tback <= $dl; }
my $arm = $T{arm} // 'none';
my $live = ($arm eq 'armed' || $arm eq 'unknown');
my $tpress = ($T{t_press} // '') =~ /^[0-9]+$/ ? $T{t_press} : undef;
my (@fires, $twrite);
for my $i (1 .. 3) {
	my $o = $T{"fire$i"}; next unless defined $o && $o ne '';
	push @fires, { i => $i, out => $o, errno => $T{"fire${i}_errno"} // '', why => $T{"fire${i}_why"} // '' };
	if ($o ne 'not-sent' && ($T{"t_write$i"} // '') =~ /^[0-9]+$/) { $twrite = $T{"t_write$i"}; }
}
my @sent = grep { $_->{out} ne 'not-sent' } @fires;
my $p4cancel = grep { $_->{out} eq 'errno' && $_->{why} eq 'p4 store returns' && $_->{errno} =~ /^(125|16|11)$/ } @sent;
my $e6ok = ($F{e6} // '') =~ /^0+$/;
push @note, "SERIES STOP: E6 (PARAM env[0] after the return) is $F{e6}, not 0 (A1.4)" if ($F{e6} // '') ne '' && !$e6ok;
push @note, "SERIES STOP: the arm command exited $T{arm_code} (slot mismatch or read failure, A8.4)" if $arm eq 'not-sent' && ($T{arm_code} // '') =~ /^9[234]$/;
push @note, "SERIES STOP: BOOT is not the daily image after the return" if ($F{boot_after} // '') eq 'bad';
my $binding_ok = ($T{binding} // '') eq 'ok';
my $setup_off = $tok ne '' && ($T{e1_setup} // '') eq "not ready: no gate token $tok";
my $setup_on = $tok ne '' && ($T{e1_setup} // '') eq "standby token $tok";
my $pack_ok = ($T{e1_pack} // '') eq '1';

my ($verdict, $row, $why);
sub done { ($verdict, $row, $why) = @_; }

# ---- A10.2: per-step items (only for rows that say "by A10.2") ------------------------------------
sub fire_ok { my ($i, $e, $w) = @_; my ($f) = grep { $_->{i} == $i } @fires; return $f && $f->{out} eq 'errno' && $f->{errno} eq $e && $f->{why} eq $w; }
# a fire write that returned an errno other than the planned one (an unknown outcome is missing
# evidence, never a FAIL item: A8.4)
sub any_other_errno { my %ok = @_; for my $f (@fires) { next unless $f->{out} eq 'errno'; return 1 if !$ok{$f->{i}} || $f->{errno} ne $ok{$f->{i}}; } return 0; }
sub after_equal {
	my $pd = $F{p0a_dir} // ''; return undef if $pd eq '';
	my %a = facts("$P/after-checks.txt"); my %b = facts("$pd/panic/after-checks.txt");
	return undef unless %a && %b;
	for my $k (qw(battery rtc_alarm_irq rtc_dmesg e6)) { return 0 unless defined $a{$k} && defined $b{$k} && $a{$k} eq $b{$k}; }
	return 1;
}
sub ordered { my @want = @_; my $k = 0; for my $l (@e2a) { $k++ if $k < @want && $l =~ $want[$k]; } return $k == @want; }
sub a102 {
	my (@fail, @miss);
	my $anypanic = $e1panic || e2has(qr/Kernel panic/) || e2has(qr/trial panic reset: panic on CPU/);
	push @fail, 'E7: three or more passes, or W2/W5 failing' if $e7bad;
	push @miss, 'E7 two-pass' unless $e7two;
	if ($step eq 'P0a') {
		push @fail, 'Kernel panic' if $e1panic || e2has(qr/Kernel panic/);
		push @fail, 'armed' if $arm eq 'armed' || e2has(qr/trial panic reset: armed token/);
		push @fail, 'commit or panic on CPU' if e2has(qr/trial panic reset: (commit|panic on CPU)/);
		push @fail, 'another errno' if ($arm eq 'refused' && $T{arm_errno} ne '19') || @sent;
		push @miss, 'not ready: no gate token T' unless $setup_off;
		push @miss, 'panic-test: pack <nonce>' unless $pack_ok;
		push @miss, 'binding' unless $binding_ok;
		push @miss, 'errno 19 arm refused: not set up after both slot reads' unless $arm eq 'refused' && $T{arm_errno} eq '19' && ($T{arm_why} // '') eq 'not set up';
		push @miss, 'ordinary witness' unless $witness;
		push @miss, 'E6 0' unless $e6ok;
		push @miss, 'A9.3 baseline' unless ($F{a93_pre} // '') eq 'ok' && ($F{c0} // '') =~ /^[0-9]+$/;
		push @miss, 'RECOVERY restored and verified' unless ($F{recovery_verified} // '') eq '1';
	} elsif ($step eq 'P0x') {
		my $seq = $w15 && ($E{pattern} // '') eq 'entry-mrst-normal';
		push @fail, 'E7 reports the two-pass pattern or another sequence' if $e7have && $E{w1} eq 'pass' && $w14 && !$seq;
		push @fail, 'not back within 15 min of the press' unless defined $tpress && back_by($tpress + 900);
		@miss = grep { $_ ne 'E7 two-pass' } @miss;
		@fail = grep { $_ !~ /^E7: three or more/ || !$seq } @fail;	# the extra pass is the point of P0x
		push @miss, 'E7 entry, MRST, normal SWRESET with W1-W5' unless $seq;
		push @miss, 'E6 0' unless $e6ok;
	} elsif ($step eq 'P0b') {
		push @fail, 'arm errno' if $arm eq 'refused';
		push @fail, 'refused / SWRESET returned / no panic decision latched' if e2has(qr/trial panic reset: (refused:|SWRESET returned|no panic decision latched)/);
		push @miss, 'standby token T' unless $setup_on;
		push @miss, 'armed' unless $arm eq 'armed';
		push @miss, 'ordinary witness' unless $witness;
		push @miss, 'E6 0' unless $e6ok;
	} elsif ($step eq 'P8') {
		push @fail, 'a panic' if $anypanic;
		push @fail, 'armed' if $arm eq 'armed' || e2has(qr/trial panic reset: armed token/);
		push @fail, 'another errno' if ($arm eq 'refused' && $T{arm_errno} ne '19') || any_other_errno(1 => '19');
		push @miss, 'not ready: no gate token T' unless $setup_off;
		push @miss, 'errno 19 arm refused: not set up' unless $arm eq 'refused' && $T{arm_errno} eq '19' && ($T{arm_why} // '') eq 'not set up';
		push @miss, 'errno 19 refused: panic reset not ready' unless fire_ok(1, '19', 'panic reset not ready');
		push @miss, 'ordinary witness' unless $witness;
	} elsif ($step eq 'N1' || $step eq 'N2') {
		push @fail, 'a panic' if $anypanic;
		push @fail, 'arm errno' if $arm eq 'refused';
		push @miss, 'armed' unless $arm eq 'armed';
		if ($step eq 'N1') {
			push @fail, 'another errno' if any_other_errno(1 => '22', 2 => '114');
			push @miss, 'errno 22 refused: malformed' unless fire_ok(1, '22', 'malformed');
			push @miss, 'errno 114 refused: duplicate' unless fire_ok(2, '114', 'duplicate');
		} else {
			push @fail, 'another errno' if any_other_errno(1 => '13');
			push @miss, 'errno 13 refused: wrong nonce' unless fire_ok(1, '13', 'wrong nonce');
		}
		push @miss, 'ordinary witness' unless $witness;
	} elsif ($step eq 'P1' || $step eq 'P4') {
		push @fail, 'arm errno' if $arm eq 'refused';
		push @fail, 'refused / SWRESET returned / no panic decision latched' if e2has(qr/trial panic reset: (refused:|SWRESET returned|no panic decision latched)/);
		push @fail, 'the write returned an errno' if grep { $_->{out} eq 'errno' } @sent;
		my $ae = after_equal();
		push @fail, 'A9.3 after-checks differ from P0a' if defined $ae && !$ae;
		push @miss, 'A9.3 after-checks equal to P0a' unless $ae;
		push @miss, 'armed' unless $arm eq 'armed';
		push @miss, 'E6 0' unless $e6ok;
		my $commit_last = $last_series =~ /trial panic reset: commit on CPU/;
		if ($step eq 'P1') {
			push @miss, 'E2: firing p1, Kernel panic, panic on CPU token T, Rebooting in 1 seconds.., commit (last)' unless $e2acc && $commit_last &&
				ordered(qr/panic-test: firing p1 pack \Q$nonce\E$/, qr/Kernel panic/, qr/trial panic reset: panic on CPU[0-9]+ token \Q$tok\E;/, qr/Rebooting in 1 seconds\.\./, qr/trial panic reset: commit on CPU/);
		} else {
			my ($fl) = grep { /panic-test: p4 firing pack \Q$nonce\E in s2idle suspend_noirq: WTCON 0x([0-9a-f]+) WTDAT 0x([0-9a-f]+)/ } @e2a;
			my $wok = 0;
			if ($fl && $fl =~ /WTCON (0x[0-9a-f]+|0) WTDAT (0x[0-9a-f]+|0) /) { my ($c, $d) = (hex($1), hex($2)); $wok = (($c & 0x20) == 0 && $d != 0); }
			my ($cl) = grep { /trial panic reset: commit on CPU/ } @e2a;
			my $cok = 0;
			if ($cl && $cl =~ /disable (0x[0-9a-f]+|0) mask (0x[0-9a-f]+|0) pend/) { my ($a, $b) = (hex($1), hex($2)); $cok = (($a >> 24) & 1) && (($b >> 24) & 1); }
			push @miss, 'E2: p4 entering s2idle, p4 firing (ENABLE 0, valid read), panic on CPU token T, commit with 0x408/0x40c bit 24, commit last' unless $e2acc && $commit_last && $wok && $cok &&
				ordered(qr/panic-test: p4 pack \Q$nonce\E: entering s2idle$/, qr/panic-test: p4 firing pack \Q$nonce\E /, qr/trial panic reset: panic on CPU[0-9]+ token \Q$tok\E;/, qr/trial panic reset: commit on CPU/);
		}
	} else { return ('INCONCLUSIVE', "unknown step '$step'"); }
	return ('FAIL', 'FAIL item: ' . join('; ', @fail)) if @fail;
	if (!@miss) {
		# (A2 accepted residual) a panic line beside an ordinary restart is never a route PASS
		return ('INCONCLUSIVE', 'a panic line and an ordinary restart in one run (A2 residual)')
			if (e2has(qr/Kernel panic|trial panic reset: panic on CPU/) && e2has(qr/trial panic reset: ordinary restart token/));
		return ('PASS', 'every A10.2 item present');
	}
	return ('INCONCLUSIVE', 'missing: ' . join('; ', @miss));
}

# ---- A10.3: the first matching row ------------------------------------------------------------------
my $arm_steps = ($step =~ /^(P0b|N1|N2|P1|P4)$/);
if (!defined $tdisp && ($F{request} // '') eq '') { done('INCONCLUSIVE', '0', 'no reboot request was dispatched (no T_disp): no trial boot'); }
elsif (($F{request} // '') eq 'refused') { done('INCONCLUSIVE', '1', "the reboot request was refused definitely ($F{rtj_fail}): no trial boot"); }
elsif (($F{request} // '') eq 'not-launched') { done('INCONCLUSIVE', '1', 'the reboot op was never launched (rt-journal: not launched): no trial boot'); }
elsif (($F{still_boot0} // '') eq '1') {
	# row 1a: decided by the handoff's E7 window and E1/E2, never by a boot id change
	my $trial_lines = ($e1 =~ /panic-test: pack \Q$nonce\E/) || $e2acc;
	if (($H{w1} // '') eq 'pass' && ($H{entry} // '') eq '1' || $trial_lines) {
		done('INCONCLUSIVE', '1a', 'confirmed trial entry after the dispatch: score again against the original T_disp with the return evidence (unresolved)');
	} elsif (($H{w1} // '') eq 'pass' && ($H{w2} // '') eq 'pass' && ($H{w3} // '') eq 'pass' && ($H{w4} // '') eq 'pass' && ($H{handoff_only} // '') eq '1') {
		done('INCONCLUSIVE', '1a', 'no trial boot: 4.9 kept its boot id 6 min after the dispatch and the handoff window shows only handoff passes (no force restart)');
	} else {
		done('INCONCLUSIVE', '1a', 'unresolved: 4.9 kept its boot id 6 min after the dispatch; '.(%H ? 'the handoff window is not conclusive' : 'no handoff last_kmsg evaluated yet').'; the series pauses (no force restart)');
	}
}
elsif (($F{back} // '') ne '1' && ($F{back} // '') ne '0') { done('INCONCLUSIVE', '-', 'unresolved: run-trial.sh did not establish whether the phone came back to Lineage (collect the return evidence and score again)'); }
elsif ($e2acc && !$live && e2has(qr/trial panic reset: (panic on CPU|commit on CPU|SWRESET returned)/)) { done('FAIL', '2', 'a route line in E2 without live exposure: the arm stage did not hold'); }
elsif ($back && $e7bad && !($step eq 'P0x' && defined $tpress && $w15 && ($E{pattern} // '') eq 'entry-mrst-normal')) {
	done('FAIL', '3', "E7: $passes passes, W2 $E{w2}, W5 $E{w5}");
}
elsif (@sent && $p4cancel) {
	if (back_by($tdisp + 360) && $witness) { done('INCONCLUSIVE', '4', 'p4 cancelled with the matching shell text: no route exercised'); }
	elsif (!back_by($tdisp + 360)) { done('FAIL', '4', 'p4 cancelled but not back by T_disp + 6 min'); }
	else { done('INCONCLUSIVE', '4', 'p4 cancelled; back without an ordinary witness'); }
}
elsif (@sent) {
	if (defined $twrite && back_by($twrite + 180)) { my ($v, $w) = a102(); done($v, '5', $w); }
	else { done('FAIL', '5', 'a fire write was sent and the phone was not back by T_write + 3 min (A10.4)'); }
}
elsif ($live) {
	if (back_by($tdisp + 360)) {
		my $nat = e2has(qr/Kernel panic|trial panic reset: panic on CPU/);
		if ($step eq 'P4' && $nat) {
			if (e2has(qr/trial panic reset: SWRESET returned/) || $e7bad) { done('FAIL', '6', 'P4-natural: the route misbehaved after armed'); }
			else { done('INCONCLUSIVE', '6', 'P4-natural: a natural panic after the arm (route evidence, not scored as PASS)'); }
		} else {
			my ($v, $w) = a102();
			if ($arm eq 'unknown' && $v ne 'FAIL') { done('INCONCLUSIVE', '6', 'the arm outcome is unknown (live exposure)'); }
			else { done($v, '6', $w); }
		}
	} else { done('FAIL', '6', 'live exposure and not back by T_disp + 6 min (A10.4)'); }
}
elsif ($step eq 'P0x' && !defined $tpress) {
	if (!back_by($tdisp + 360)) {
		if ($e1panic) { done('INCONCLUSIVE', '7a/8', 'no press recorded, not back, Kernel panic in E1: the designed halt; the series pauses until it is read'); push @note, 'PAUSE: read the panic before the next run'; }
		else { done('FAIL', '7a/9', 'no press recorded and not back by T_disp + 6 min: the ordinary path did not return (A10.4)'); }
	} elsif ($e7have && $E{w1} eq 'pass' && $passes > 0 && ($E{pattern} // '') ne 'two-pass') { done('FAIL', '7a', "no press recorded and E7 shows a reset anomaly ($E{classes})"); }
	elsif ($w15 && ($E{pattern} // '') eq 'two-pass' && $witness) { done('INCONCLUSIVE', '7a', 'no press recorded; an ordinary return: repeat P0x'); }
	else { done('INCONCLUSIVE', '7a', 'no press recorded; evidence missing or unreadable'); }
}
else {
	my $dl = ($step eq 'P0x') ? $tpress + 900 : $tdisp + 360;
	if (back_by($dl)) {
		if (!$binding_ok) { done('INCONCLUSIVE', '7', 'binding failed (' . ($T{binding} // 'not run') . ')'); }
		elsif ($arm eq 'not-sent' && ($T{arm_code} // '') =~ /^9[01]$/) { done('INCONCLUSIVE', '7', "the arm command exited $T{arm_code} (boot or token mismatch)"); }
		elsif ($arm_steps && $arm eq 'refused') { done('INCONCLUSIVE', '7', "a refusal not planned: arm errno $T{arm_errno} ($T{arm_why})"); }
		else { my ($v, $w) = a102(); done($v, '7', $w); }
	} elsif ($e1panic) { done('INCONCLUSIVE', '8', 'not back, Kernel panic in E1: the designed halt (A10.4); the series pauses until the panic is read'); push @note, 'PAUSE: read the panic before the next run'; }
	else { done('FAIL', '9', 'not back and no panic in E1: the ordinary path did not return (A10.4)'); }
}
my $cause = $verdict eq 'FAIL' ? 'FAIL' : 'INCONCLUSIVE';
my $cwhy = $verdict eq 'FAIL' ? 'RETURNED is FAIL' : 'no pre-bounce witness and the sboot counter coverage is not established in this series (A10.2)';
my @out = ("RETURNED $verdict (row $row): $why", "CAUSE $cause: $cwhy", map { "NOTE $_" } @note);
print "$_\n" for @out;
if (-d $P && open(my $o, '>', "$P/verdict.txt")) { print $o "$_\n" for @out; close $o; }
exit 0;

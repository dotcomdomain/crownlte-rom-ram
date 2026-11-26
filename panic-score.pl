#!/usr/bin/perl
# panic-score.pl <trial dir>: RETURNED and CAUSE of one panic-restart run (design r8 A10.2, A10.3).
# Offline: reads only files the run left in <trial dir> (and the run's ledger file), prints the
# verdict lines and writes them to <trial dir>/panic/verdict.txt. Run again by hand after new
# evidence (row 1a: after restore-after-hang.sh --status --panic <trial dir>). The series gate
# (run-trial.sh) uses only the verdict run-trial.sh recorded once in the ledger.
#
# Inputs (each optional; a missing input is missing evidence, never a pass):
#   panic/facts.txt        run-trial.sh: step nonce reset t_disp boot0 request (refused|request)
#                          rtj_fail still_boot0 t_still back t_back t_unseen boot_seen boot1
#                          boot_evid_end e6 boot_after boot_flash final_pair final_boot boot_final
#                          (fix5) e2_boot e7_boot (fix6) r1a_poll t_r1a
#                          a93_pre c0 recovery_verified e2_xfer e7_xfer p0a_after p0a_nonce
#   panic/run.txt          ledger (the ledger directory), daily (daily_boot_sha256)
#   <ledger>/<nonce>       the durable intent and outcome lines of panic-trial.sh (A8.4)
#   panic/trial-facts.txt  panic-trial.sh: binding token e1_setup e1_pack e1_panic arm arm_errno
#                          arm_why arm_code t_arm fire<n> fire<n>_payload fire<n>_errno fire<n>_why
#                          t_write<n> t_press
#   panic/e7.txt           panic-e7.pl window on panic/last_kmsg-after.bin
#   first-return-pmsg.bin  E2 (the trial's console zone as 4.9 reads it)
#   panic/closure.txt      restore-after-hang.sh --status --panic: the fenced closure (closure ok,
#                          t_closure, boot, lk_xfer, pmsg_xfer; (fix6) closure_boot, lk_boot,
#                          pmsg_boot); with it panic/e7-handoff.txt (the
#                          window of panic/last_kmsg-handoff.bin) and panic/pmsg-handoff.bin (E2)
#   serial-ready.bin, serial-ready.at-stop.bin, panic/trial/binding.out   E1
#   panic/after-checks.txt and panic/p0a-after-checks.txt   the A9.3 after-checks (P1, P4); (fix2)
#                          the second is the P0a PASS's, copied by run-trial.sh from the ledger record
#                          and accepted only with the recorded sha256 (p0a_after)
# Facts files are "key=value" lines; the last line of a key counts.
# Output: "RETURNED <PASS|FAIL|INCONCLUSIVE> (row <r>): <why>", "CAUSE <FAIL|INCONCLUSIVE>: <why>",
# and NOTE lines (SERIES STOP, PAUSE, row 1a). CAUSE is FAIL whenever RETURNED is FAIL, else
# INCONCLUSIVE in this series (A10.2: no pre-bounce witness, the sboot counter's coverage not
# established).
# (fix1) Every RETURNED PASS also needs the final fenced RECOVERY verification (8763860c) and BOOT =
# daily_boot_sha256 at the final verdict (A10.4), (fix2) as one pair bound to one boot id, the boot of
# the return evidence (boot_seen = boot1 = boot_evid_end = final_boot); (fix5, item 4) E2 and E7 count
# only when bound to boot1 (e2_boot, e7_boot: the boot id read right before and right after each pull
# agreed and is boot1); unbound they are missing evidence, so never a PASS or a FAIL item (INCONCLUSIVE);
# a series-stop item (E6 read and not 0, arm exit
# 92-94, BOOT not the daily image or unreadable at any check) turns a PASS into INCONCLUSIVE.
# (fix6) Row 1a only from run-trial.sh's deadline poll (still_boot0=1 with t_still at or after
# T_disp + 6 min); the closure's E7/E2 count only when read on the closure's boot (lk_boot, pmsg_boot =
# closure_boot); and any recorded evidence boot mismatch (E2/E7 of the return, or of the closure) turns
# a PASS into INCONCLUSIVE in every step (a FAIL comes only from evidence that is bound).
use strict; use warnings;
use Time::Local qw(timegm);
use Digest::SHA qw(sha256_hex);

my $NUM = qr/^[0-9]+$/;
# A10.3's 6 min after T_disp, 3 min after T_write, 15 min after T_press; (fix2) PANIC_T6/T3/T15 as in
# panic-lib.sh (the host test shortens them, so that the run's polling and this scoring agree); leave unset
my ($T6, $T3, $T15) = map { my ($e, $d) = @$_; (defined $ENV{$e} && $ENV{$e} =~ /^[1-9][0-9]{0,4}$/) ? $ENV{$e} : $d } (['PANIC_T6', 360], ['PANIC_T3', 180], ['PANIC_T15', 900]);
sub facts { my %h; open(my $f, '<', $_[0]) or return %h; while (<$f>) { s/\r?\n\z//; $h{$1} = $2 if /^([A-Za-z0-9_]+)=(.*)$/ } return %h; }
sub slurp { open(my $f, '<:raw', $_[0]) or return undef; local $/; my $d = <$f>; return $d; }
sub num { my $v = shift; return (defined $v && $v =~ $NUM) ? $v : undef; }
# (fix5, item 5) the A9.3 after-checks compared with P0a's (after_equal) and the one readability rule
# for them (readable, below). "panic-score.pl --readable <after-checks file>" applies that rule for
# run-trial.sh's P1/P4 baseline gate (panic-lib.sh pt_baseline_ok): prints "readable" (exit 0) or
# "unreadable <key>" for the first key without a readable value (exit 1). Nothing else is read.
my @AFTER_KEYS = qw(battery rtc_alarm_irq rtc_alrm_pending rtc_alrm_time rtc_alrm_date rtc_dmesg e6);
if (@ARGV && $ARGV[0] eq '--readable') {
	die "usage: panic-score.pl --readable <after-checks file>\n" unless @ARGV == 2;
	my %a = facts($ARGV[1]);
	for my $k (@AFTER_KEYS) { unless (readable($k, $a{$k})) { print "unreadable $k\n"; exit 1; } }
	print "readable\n"; exit 0;
}
my $D = shift or die "usage: panic-score.pl <trial dir>\n";
my $P = "$D/panic";
my %F = facts("$P/facts.txt");
my %R = facts("$P/run.txt");
my %T = facts("$P/trial-facts.txt");
my %C = facts("$P/closure.txt");
my $step = $F{step} // '';
my $nonce = $F{nonce} // '';
my $tok = ($T{token} // '') =~ /^[0-9a-f]{16}$/ ? $T{token} : '';
my (@note, @stop);

# ---- (fix1, finding 9) the durable ledger: an intent without a recorded outcome is outcome unknown
my (%intent, %lout);
if (($R{ledger} // '') ne '' && $nonce =~ /^[0-9a-f]{16}$/ && open(my $lf, '<', "$R{ledger}/$nonce")) {
	while (<$lf>) {
		s/\r?\n\z//;
		next unless /^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z (intent|outcome) (arm|fire[1-3])(?: (.*))?$/;
		my $t = eval { timegm($6, $5, $4, $3, $2 - 1, $1) };
		if ($7 eq 'intent') { $intent{$8} = $t // 0 unless defined $intent{$8} } else { $lout{$8} = $9 // '' }
	}
	close $lf;
}
# outcome <key> <facts outcome> <t fact> <none is an outcome>: (outcome, errno, code) from trial-facts,
# else the ledger's outcome line, else "unknown" when an intent (ledger) or the dispatch time
# (trial-facts) exists. For the arm, "none" means not dispatched; for a fire write it is an outcome
# (dispatched, no confirmation).
sub outcome {
	my ($k, $o, $t, $nio) = @_;
	return ($o, undef, undef) if defined $o && $o ne '' && ($o ne 'none' || $nio);
	if (defined $lout{$k}) {
		my @w = split / /, $lout{$k};
		my ($e) = $lout{$k} =~ /\berrno ([0-9]+)\b/; my ($c) = $lout{$k} =~ /\bexit ([0-9]+)\b/;
		return ($w[0] // 'unknown', $e, $c);
	}
	if (defined $intent{$k} || defined num($t)) {
		push @note, "$k: the intent is recorded without an outcome: outcome unknown (A8.4)";
		return ('unknown', undef, undef);
	}
	return ('none', undef, undef);
}
my ($arm, $le, $lc) = outcome('arm', $T{arm}, $T{t_arm}, 0);
# a fact that is there but empty falls back to the ledger's value too
sub nz { for (@_) { return $_ if defined $_ && $_ ne '' } return ''; }
my $arm_errno = nz($T{arm_errno}, $le); my $arm_code = nz($T{arm_code}, $lc);
my $live = ($arm eq 'armed' || $arm eq 'unknown');
my (@fires, $twrite);
for my $i (1 .. 3) {
	# a write that left no trace at all (no outcome, no intent, no dispatch time) was not sent
	next unless ($T{"fire$i"} // '') ne '' || defined $lout{"fire$i"} || defined $intent{"fire$i"} || defined num($T{"t_write$i"});
	my ($o, $e) = outcome("fire$i", $T{"fire$i"}, $T{"t_write$i"}, 1);
	my $tw = num($T{"t_write$i"}) // $intent{"fire$i"};
	push @fires, { i => $i, out => $o, errno => nz($T{"fire${i}_errno"}, $e), why => $T{"fire${i}_why"} // '' };
	$twrite = $tw if $o ne 'not-sent' && defined $tw;
}
my @sent = grep { $_->{out} ne 'not-sent' } @fires;
my $p4cancel = grep { $_->{out} eq 'errno' && $_->{why} eq 'p4 store returns' && $_->{errno} =~ /^(125|16|11)$/ } @sent;

# ---- row 1a: the run never left boot BOOT0 by T_disp + 6 min; the evidence comes from the closure
my $r1a = ($F{still_boot0} // '') eq '1';
# (fix6, item 3) the closure verified RECOVERY and BOOT on closure_boot; its evidence counts only when
# read on that boot (lk_boot / pmsg_boot: the boot id before and after the read, both closure_boot)
my $cboot = $C{closure_boot} // '';
my $closure_ok = ($C{closure} // '') eq 'ok' && defined num($C{t_closure}) && ($R{daily} // '') =~ /^[0-9a-f]{64}$/ && ($C{boot} // '') eq $R{daily} &&
	$cboot ne '' && $cboot ne 'mismatch';
# ---- (fix5, item 4) the return evidence's boot: E2 and E7 count only when the boot id read right before
# and right after each pull was one boot (run-trial.sh records it as e2_boot / e7_boot, "mismatch"
# otherwise) and that boot is boot1, the return's boot; anything else is not evidence; (fix6) row 1a:
# the closure's evidence, bound to closure_boot the same way
my $b1f = $F{boot1} // '';
my $e2bound = $r1a ? ($closure_ok && ($C{pmsg_boot} // '') eq $cboot) : ($b1f ne '' && ($F{e2_boot} // '') eq $b1f);
my $e7bound = $r1a ? ($closure_ok && ($C{lk_boot} // '') eq $cboot) : ($b1f ne '' && ($F{e7_boot} // '') eq $b1f);
# (fix6, item 4) a recorded binding failure (a boot fact that is not the evidence's boot, or a transfer
# recorded without its boot fact) is never a PASS, in every step
my @evmis;
my ($ef, $eb, $ew) = $r1a ? (\%C, $cboot, "the closure's boot") : (\%F, $b1f, "the return's boot");
for ($r1a ? (['E2 (closure pmsg)', 'pmsg', $e2bound], ['E7 (closure last_kmsg)', 'lk', $e7bound]) : (['E2 (pmsg)', 'e2', $e2bound], ['E7 (last_kmsg)', 'e7', $e7bound])) {
	my ($n, $k, $ok) = @$_;
	next if $ok;
	my $on = $ef->{"${k}_boot"} // 'an unrecorded boot'; my $want = $eb eq '' ? 'unknown' : $eb;
	push @evmis, "$n was not read on $ew (read on $on, $ew $want)" if defined $ef->{"${k}_boot"} || defined $ef->{"${k}_xfer"};
	push @note, "$n is not bound to $ew (pulled on $on, $ew $want): not evidence" if ($ef->{"${k}_xfer"} // '') eq 'ok';
}
# ---- E2: accepted only from a whole transfer and with this boot's token ------------------------------
my ($e2file, $e2xfer) = $r1a ? ("$P/pmsg-handoff.bin", ($C{pmsg_xfer} // '')) : ("$D/first-return-pmsg.bin", ($F{e2_xfer} // ''));
my @e2; my $e2acc = 0; my $e2avail = 0;
if ($e2xfer eq 'ok' && $e2bound && defined(my $d = slurp($e2file))) {
	$e2avail = 1;	# (fix2, finding 6) a whole transfer: E2 is available (whether or not accepted)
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
# ---- E7: the return's window, or (row 1a) the closure's; only from a whole transfer -------------------
my %E = $r1a ? facts("$P/e7-handoff.txt") : facts("$P/e7.txt");
my $e7xfer = (($r1a ? $C{lk_xfer} : $F{e7_xfer}) // '') eq 'ok' && $e7bound;
%E = () unless $e7xfer;
my $e7have = ($E{w1} // '') ne '';
my $w14 = $e7have && $E{w1} eq 'pass' && ($E{w2} // '') eq 'pass' && ($E{w3} // '') eq 'pass' && ($E{w4} // '') eq 'pass';
my $w15 = $w14 && ($E{w5} // '') eq 'pass';
my $passes = $E{passes} // 0;
my $e7bad = $e7have && ($E{w1} eq 'pass') && (($passes >= 3) || ($E{w2} // '') eq 'fail' || ($E{w5} // '') eq 'fail');
my $e7two = $w14 && ($E{w5} // '') ne 'fail' && ($E{pattern} // '') eq 'two-pass';
# ---- the run's facts -------------------------------------------------------------------------------
my $tdisp = num($F{t_disp});
my $tback = num($F{t_back});
my $tstill = num($F{t_still});
my $tclos = num($C{t_closure});
my $tpress = num($T{t_press});
# back_state <deadline>: yes | no | unknown (was the phone back on Lineage after the trial by then?)
sub back_state {
	my $dl = shift; return 'unknown' unless defined $dl;
	if ($r1a) {
		# 4.9 still answered with BOOT0 at t_still: a return from the trial came after it
		return 'no' if defined $tstill && $dl <= $tstill;
		return 'yes' if $closure_ok && defined $tclos && $tclos <= $dl;
		return 'unknown';
	}
	# (fix2, finding 3) never seen back: "no" for a deadline up to the end of the polling (t_unseen)
	if (($F{back} // '') eq '0') { my $tu = num($F{t_unseen}); return (!defined $tu || $dl <= $tu) ? 'no' : 'unknown'; }
	return 'unknown' unless ($F{back} // '') eq '1' && defined $tback;
	return $tback <= $dl ? 'yes' : 'no';
}
my $is_back = $r1a ? $closure_ok : (($F{back} // '') eq '1');
my $e6 = num($F{e6}); my $e6ok = defined $e6 && $e6 == 0;
my $daily_ok = sub { my $k = shift; return ($F{$k} // '') eq 'ok'; };
# ---- series-stop items (A8.4 exit 92-94, A9.3/A10.4 E6 and BOOT); each also keeps a PASS from it
push @stop, "E6 (PARAM env[0] after the return) is $e6, not 0 (A1.4)" if defined $e6 && $e6 != 0;
# (fix3, item 1) the raw env block read whole after the return but without its 0xcafe0003 magic
push @stop, "E6: PARAM's raw env block has no 0xcafe0003 magic after the return (A1.4: sboot falls back to the factory copy, REBOOT_MODE 4)" if ($F{e6} // '') eq 'nomagic';
push @stop, "the arm command exited $arm_code (slot mismatch or read failure, A8.4)" if $arm eq 'not-sent' && $arm_code =~ /^9[234]$/;
push @stop, "BOOT is not the daily image after the flash ($F{boot_flash}): no trial boot" if defined $F{boot_flash};
push @stop, "BOOT is not the daily image after the return ($F{boot_after})" if defined $F{boot_after} && $F{boot_after} ne 'ok';
push @stop, "BOOT is not verified as the daily image at the final verdict ($F{boot_final})" if defined $F{boot_final} && $F{boot_final} ne 'ok';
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
# (fix1, finding 10) a readable after-check value: never "unreadable" or empty; numbers for counts
# (fix2, finding 8) per key; the RTC alarm's time and date are compared too. (fix5, item 5) The one rule:
# run-trial.sh's P1/P4 baseline gate uses it too (--readable above)
sub readable { my ($k, $v) = @_; return 0 unless defined $v && $v ne '' && $v ne 'unreadable';
	return $v =~ $NUM if $k eq 'rtc_dmesg' || $k eq 'e6'; return $v =~ /^(yes|no)$/ if $k eq 'rtc_alarm_irq' || $k eq 'rtc_alrm_pending';
	return $v =~ /^[0-9*]{2}:[0-9*]{2}:[0-9*]{2}$/ if $k eq 'rtc_alrm_time'; return $v =~ /^[0-9*]{4}-[0-9*]{2}-[0-9*]{2}$/ if $k eq 'rtc_alrm_date';
	return $v =~ /^[A-Za-z][A-Za-z ]*$/ if $k eq 'battery'; return 0; }
# (fix2, finding 4) P0a's after-checks only from panic/p0a-after-checks.txt with the recorded sha256
# (the P0a PASS that opened the gate); anything else is missing evidence
sub after_equal {
	my $want = $F{p0a_after} // ''; return undef unless $want =~ /^[0-9a-f]{64}$/;
	my $raw = slurp("$P/p0a-after-checks.txt"); return undef unless defined $raw && sha256_hex($raw) eq $want;
	my %a = facts("$P/after-checks.txt"); my %b = facts("$P/p0a-after-checks.txt");
	my $miss = 0;
	for my $k (@AFTER_KEYS) {
		if (!readable($k, $a{$k}) || !readable($k, $b{$k})) { $miss = 1; next; }
		return 0 if $a{$k} ne $b{$k};
	}
	return $miss ? undef : 1;
}
# ordered_idx <re...>: the indexes of the first in-order match of each in E2, or () if incomplete
sub ordered_idx { my @want = @_; my @ix; for my $i (0 .. $#e2a) { push @ix, $i if @ix < @want && $e2a[$i] =~ $want[scalar @ix]; } return @ix == @want ? @ix : (); }
sub ordered { my @ix = ordered_idx(@_); return @ix > 0; }
sub a102 {
	my (@fail, @miss);
	my $anypanic = $e1panic || e2has(qr/Kernel panic/) || e2has(qr/trial panic reset: panic on CPU/);
	push @fail, 'E7: three or more passes, or W2/W5 failing' if $e7bad;
	push @miss, 'E7 two-pass' unless $e7two;
	# (fix1, finding 2) A10.4 for every step: RECOVERY restored and verified (8763860c) and BOOT the
	# daily image, both by the final verdict; unreadable is not a pass
	push @miss, 'RECOVERY restored and verified by the final verdict' unless ($F{recovery_verified} // '') eq '1';
	push @miss, 'BOOT = daily_boot_sha256 at the final verdict' unless $daily_ok->('boot_final');
	# (fix2, finding 5) the final pair bound to one boot id, and the return evidence from that boot
	my $b1 = $F{boot1} // '';
	push @miss, 'the final RECOVERY/BOOT pair and the return evidence on one boot' unless ($F{final_pair} // '') eq 'bound' && $b1 ne '' &&
		($F{final_boot} // '') eq $b1 && ($F{boot_evid_end} // '') eq $b1 && ($F{boot_seen} // '') eq $b1;
	if ($step eq 'P0a') {
		push @fail, 'Kernel panic' if $e1panic || e2has(qr/Kernel panic/);
		push @fail, 'armed' if $arm eq 'armed' || e2has(qr/trial panic reset: armed token/);
		push @fail, 'commit or panic on CPU' if e2has(qr/trial panic reset: (commit|panic on CPU)/);
		push @fail, 'another errno' if ($arm eq 'refused' && $arm_errno ne '19') || @sent;
		push @miss, 'not ready: no gate token T' unless $setup_off;
		push @miss, 'panic-test: pack <nonce>' unless $pack_ok;
		push @miss, 'binding' unless $binding_ok;
		push @miss, 'errno 19 arm refused: not set up after both slot reads' unless $arm eq 'refused' && $arm_errno eq '19' && ($T{arm_why} // '') eq 'not set up';
		push @miss, 'ordinary witness' unless $witness;
		push @miss, 'E6 0' unless $e6ok;
		push @miss, 'A9.3 baseline' unless ($F{a93_pre} // '') eq 'ok' && defined num($F{c0});
		# (fix1, finding 8) P0a gates P0x: its E7 window must pass W1-W5 (A10.2 "the series stops
		# before P0x"), W5 included
		push @miss, 'E7 window passing W1-W5 (the P0x gate)' unless $w15;
	} elsif ($step eq 'P0x') {
		my $seq = $w15 && ($E{pattern} // '') eq 'entry-mrst-normal';
		push @fail, 'E7 reports the two-pass pattern or another sequence' if $e7have && $E{w1} eq 'pass' && $w14 && !$seq;
		push @fail, 'not back within 15 min of the press' if defined $tpress && back_state($tpress + $T15) eq 'no';
		push @miss, 'back within 15 min of the press' unless defined $tpress && back_state($tpress + $T15) eq 'yes';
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
		# (A10.2: no E6 item for P8, N1, N2; an E6 read that is not 0 still stops the series)
		push @fail, 'a panic' if $anypanic;
		push @fail, 'armed' if $arm eq 'armed' || e2has(qr/trial panic reset: armed token/);
		push @fail, 'another errno' if ($arm eq 'refused' && $arm_errno ne '19') || any_other_errno(1 => '19');
		push @miss, 'not ready: no gate token T' unless $setup_off;
		push @miss, 'errno 19 arm refused: not set up' unless $arm eq 'refused' && $arm_errno eq '19' && ($T{arm_why} // '') eq 'not set up';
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
		push @miss, 'A9.3 after-checks (readable) equal to P0a' unless $ae;
		push @miss, 'armed' unless $arm eq 'armed';
		push @miss, 'E6 0' unless $e6ok;
		my $commit_last = $last_series =~ /trial panic reset: commit on CPU/;
		if ($step eq 'P1') {
			push @miss, 'E2: firing p1, Kernel panic, panic on CPU token T, Rebooting in 1 seconds.., commit (last)' unless $e2acc && $commit_last &&
				ordered(qr/panic-test: firing p1 pack \Q$nonce\E$/, qr/Kernel panic/, qr/trial panic reset: panic on CPU[0-9]+ token \Q$tok\E;/, qr/Rebooting in 1 seconds\.\./, qr/trial panic reset: commit on CPU/);
		} else {
			# (fix1, finding 11) the values come from the ordered witness: WTCON/WTDAT from the firing
			# line it matched, 0x408/0x40c from the final commit (the last trial line)
			my @ix = ordered_idx(qr/panic-test: p4 pack \Q$nonce\E: entering s2idle$/, qr/panic-test: p4 firing pack \Q$nonce\E /, qr/trial panic reset: panic on CPU[0-9]+ token \Q$tok\E;/, qr/trial panic reset: commit on CPU/);
			my ($wok, $cok) = (0, 0);
			if (@ix && $e2a[$ix[1]] =~ /panic-test: p4 firing pack \Q$nonce\E in s2idle suspend_noirq: WTCON (0x[0-9a-f]+|0) WTDAT (0x[0-9a-f]+|0) /) { my ($c, $d) = (hex($1), hex($2)); $wok = (($c & 0x20) == 0 && $d != 0); }
			if ($commit_last && $last_series =~ /disable (0x[0-9a-f]+|0) mask (0x[0-9a-f]+|0) pend/) { my ($a, $b) = (hex($1), hex($2)); $cok = (($a >> 24) & 1) && (($b >> 24) & 1); }
			push @miss, 'E2: p4 entering s2idle, p4 firing (ENABLE 0, valid read), panic on CPU token T, commit with 0x408/0x40c bit 24, commit last' unless $e2acc && $commit_last && $wok && $cok && @ix;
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
# unresolved_return <row> <deadline>: a return time that the evidence cannot place before or after it
sub unresolved_return { done('INCONCLUSIVE', $_[0], "unresolved: whether the phone was back on Lineage by $_[1] is not established") }

# ---- A10.3: the first matching row ------------------------------------------------------------------
my $arm_steps = ($step =~ /^(P0b|N1|N2|P1|P4)$/);
my $r1a_entry = 0;
if (($F{request} // '') eq 'refused') { done('INCONCLUSIVE', '1', "the reboot request was refused definitely (" . ($F{rtj_fail} // '-') . "): no trial boot"); }
elsif (($F{request} // '') eq 'not-launched') { done('INCONCLUSIVE', '1', 'the reboot op was never launched (rt-journal: not launched): no trial boot'); }
elsif (!defined $tdisp) { done('INCONCLUSIVE', '0', 'no reboot request was dispatched (no T_disp): no trial boot'); }
elsif ($r1a) {
	# (fix1, finding 3) row 1a, decided by evidence after the fenced closure, never by a boot id change:
	# a confirmed trial entry goes on to rows 2-9 against the original T_disp
	# (fix2, finding 6) this pack's nonce in a whole E2 counts as a trial line even without the token
	# (fix6, items 1, 2) only run-trial.sh's deadline poll records row 1a: t_still at or after T_disp + 6 min
	my $atdl = defined $tstill && $tstill >= $tdisp + $T6;
	my $trial_lines = ($e1 =~ /panic-test: pack \Q$nonce\E/) || $e2acc || ($nonce ne '' && grep { /\Q$nonce\E/ } @e2);
	my $entry = $e7have && $E{w1} eq 'pass' && ($E{entry} // 0) =~ /^[1-9]/;
	if (!$atdl) {
		done('INCONCLUSIVE', '1a', 'unresolved: row 1a is recorded without a BOOT0 answer at or after T_disp + 6 min (t_still ' . ($F{t_still} // 'missing') . '): not a deadline answer; the series pauses');
	} elsif ($entry || $trial_lines) {
		$r1a_entry = 1;
		push @note, 'row 1a: confirmed trial entry (' . ($entry ? 'an entry pass in the closure window' : 'trial lines in E1/E2') . '): scored under rows 2-9 against the original T_disp';
	} elsif (!$closure_ok) {
		done('INCONCLUSIVE', '1a', 'unresolved: 4.9 kept its boot id 6 min after the dispatch and no verified fenced closure is recorded (restore-after-hang.sh --status --panic <trial dir>); the series pauses (no force restart)');
	} elsif (!$e2avail) {
		# (fix2, finding 6) without a whole E2 trial console lines cannot be ruled out: never "no trial boot"
		done('INCONCLUSIVE', '1a', 'unresolved: 4.9 kept its boot id 6 min after the dispatch; the closure\'s E2 (pmsg) is not available whole, so trial console lines are not ruled out; the series pauses (no force restart)');
	} elsif ($w14 && ($E{handoff_only} // '') eq '1' && ($E{mode4_partial} // '') eq '0') {
		done('INCONCLUSIVE', '1a', 'no trial boot: 4.9 kept its boot id 6 min after the dispatch, the closure is verified and its window shows only handoff passes (no force restart)');
	} else {
		done('INCONCLUSIVE', '1a', 'unresolved: 4.9 kept its boot id 6 min after the dispatch; the closure window is not conclusive; the series pauses (no force restart)');
	}
}
if (defined $verdict) { }
elsif (!$r1a && ($F{back} // '') ne '1' && ($F{back} // '') ne '0') { done('INCONCLUSIVE', '-', 'unresolved: run-trial.sh did not establish whether the phone came back to Lineage (collect the return evidence and score again)'); }
elsif ($e2acc && !$live && e2has(qr/trial panic reset: (panic on CPU|commit on CPU|SWRESET returned)/)) { done('FAIL', '2', 'a route line in E2 without live exposure: the arm stage did not hold'); }
elsif ($is_back && $e7bad && !($step eq 'P0x' && defined $tpress && $w15 && ($E{pattern} // '') eq 'entry-mrst-normal')) {
	done('FAIL', '3', "E7: $passes passes, W2 " . ($E{w2} // '-') . ", W5 " . ($E{w5} // '-'));
}
elsif (@sent && $p4cancel) {
	my $b = back_state($tdisp + $T6);
	if ($b eq 'no') { done('FAIL', '4', 'p4 cancelled but not back by T_disp + 6 min'); }
	elsif ($b eq 'unknown') { unresolved_return('4', 'T_disp + 6 min'); }
	elsif ($witness) { done('INCONCLUSIVE', '4', 'p4 cancelled with the matching shell text: no route exercised'); }
	else { done('INCONCLUSIVE', '4', 'p4 cancelled; back without an ordinary witness'); }
}
elsif (@sent) {
	my $b = defined $twrite ? back_state($twrite + $T3) : 'unknown';
	if ($b eq 'yes') { my ($v, $w) = a102(); done($v, '5', $w); }
	elsif ($b eq 'no') { done('FAIL', '5', 'a fire write was sent and the phone was not back by T_write + 3 min (A10.4)'); }
	else { unresolved_return('5', 'T_write + 3 min'); }
}
elsif ($live) {
	my $b = back_state($tdisp + $T6);
	if ($b eq 'yes') {
		my $nat = e2has(qr/Kernel panic|trial panic reset: panic on CPU/);
		if ($step eq 'P4' && $nat) {
			if (e2has(qr/trial panic reset: SWRESET returned/) || $e7bad) { done('FAIL', '6', 'P4-natural: the route misbehaved after armed'); }
			else { done('INCONCLUSIVE', '6', 'P4-natural: a natural panic after the arm (route evidence, not scored as PASS)'); }
		} else {
			my ($v, $w) = a102();
			if ($arm eq 'unknown' && $v ne 'FAIL') { done('INCONCLUSIVE', '6', 'the arm outcome is unknown (live exposure)'); }
			else { done($v, '6', $w); }
		}
	} elsif ($b eq 'no') { done('FAIL', '6', 'live exposure and not back by T_disp + 6 min (A10.4)'); }
	else { unresolved_return('6', 'T_disp + 6 min'); }
}
elsif ($step eq 'P0x' && !defined $tpress) {
	my $b = back_state($tdisp + $T6);
	if ($b eq 'no') {
		if ($e1panic) { done('INCONCLUSIVE', '7a/8', 'no press recorded, not back, Kernel panic in E1: the designed halt; the series pauses until it is read'); push @note, 'PAUSE: read the panic before the next run'; }
		else { done('FAIL', '7a/9', 'no press recorded and not back by T_disp + 6 min: the ordinary path did not return (A10.4)'); }
	} elsif ($b eq 'unknown') { unresolved_return('7a', 'T_disp + 6 min'); }
	elsif ($e7have && $E{w1} eq 'pass' && $passes > 0 && ($E{pattern} // '') ne 'two-pass') { done('FAIL', '7a', "no press recorded and E7 shows a reset anomaly (" . ($E{classes} // '-') . ")"); }
	elsif ($w15 && ($E{pattern} // '') eq 'two-pass' && $witness) { done('INCONCLUSIVE', '7a', 'no press recorded; an ordinary return: repeat P0x'); }
	else { done('INCONCLUSIVE', '7a', 'no press recorded; evidence missing or unreadable'); }
}
else {
	my $dl = ($step eq 'P0x') ? $tpress + $T15 : $tdisp + $T6;
	my $b = back_state($dl);
	if ($b eq 'yes') {
		if (!$binding_ok) { done('INCONCLUSIVE', '7', 'binding failed (' . ($T{binding} // 'not run') . ')'); }
		elsif ($arm eq 'not-sent' && $arm_code =~ /^9[01]$/) { done('INCONCLUSIVE', '7', "the arm command exited $arm_code (boot or token mismatch)"); }
		elsif ($arm_steps && $arm eq 'refused') { done('INCONCLUSIVE', '7', "a refusal not planned: arm errno $arm_errno (" . ($T{arm_why} // '') . ')'); }
		else { my ($v, $w) = a102(); done($v, '7', $w); }
	} elsif ($b eq 'unknown') { unresolved_return('7', $step eq 'P0x' ? 'T_press + 15 min' : 'T_disp + 6 min'); }
	elsif ($e1panic) { done('INCONCLUSIVE', '8', 'not back, Kernel panic in E1: the designed halt (A10.4); the series pauses until the panic is read'); push @note, 'PAUSE: read the panic before the next run'; }
	else { done('FAIL', '9', 'not back and no panic in E1: the ordinary path did not return (A10.4)'); }
}
$why .= ' (row 1a: a confirmed trial entry)' if $r1a_entry;
push @note, map { "SERIES STOP: $_" } @stop;
if ($verdict eq 'PASS' && @stop) { ($verdict, $why) = ('INCONCLUSIVE', 'every A10.2 item present, but the series stops: ' . join('; ', @stop)); }
# (fix6, item 4) a recorded evidence boot mismatch: never a PASS (P0x included)
if ($verdict eq 'PASS' && @evmis) { ($verdict, $why) = ('INCONCLUSIVE', 'every A10.2 item present, but evidence is not bound to its boot: ' . join('; ', @evmis)); }
my $cause = $verdict eq 'FAIL' ? 'FAIL' : 'INCONCLUSIVE';
my $cwhy = $verdict eq 'FAIL' ? 'RETURNED is FAIL' : 'no pre-bounce witness and the sboot counter coverage is not established in this series (A10.2)';
my @out = ("RETURNED $verdict (row $row): $why", "CAUSE $cause: $cwhy", map { "NOTE $_" } @note);
print "$_\n" for @out;
if (-d $P && open(my $o, '>', "$P/verdict.txt")) { print $o "$_\n" for @out; close $o; }
exit 0;

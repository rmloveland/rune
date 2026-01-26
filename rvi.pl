#!/usr/bin/env perl
use strict;
use warnings;

# ----------------------------
# Core (unit-testable) section
# ----------------------------
package Viedit::Core;
use strict;
use warnings;

sub mk_state {
    my (%opt) = @_;
    my $lines = $opt{lines} // [''];
    $lines = [''] if !@$lines;

    my $E = {
        lines       => [@$lines],
        cx          => $opt{cx} // 0,
        cy          => $opt{cy} // 0,
        top         => $opt{top} // 0,
        want_x      => $opt{want_x} // ($opt{cx} // 0),
        mode        => $opt{mode} // 'NORMAL',
        pending     => undef,
        filename    => $opt{filename} // '',
        dirty       => $opt{dirty} // 0,
        status_msg  => '',
        yank_line   => '',
        has_yank    => 0,
        last_search => '',
        has_search  => 0,
        rows        => $opt{rows} // 24,
        cols        => $opt{cols} // 80,
        undo        => undef,
        insert_burst => 0,
        quit        => 0,
    };

    clamp_cursor($E);
    $E->{want_x} = $E->{cx} if !defined $opt{want_x};
    return $E;
}

sub _line_len { my ($E) = @_; return length($E->{lines}[ $E->{cy} ]); }

sub clamp_cursor {
    my ($E) = @_;
    $E->{cy} = 0 if $E->{cy} < 0;
    my $maxy = @{$E->{lines}} - 1;
    $E->{cy} = $maxy if $E->{cy} > $maxy;
    $E->{cx} = 0 if $E->{cx} < 0;
    my $len = length($E->{lines}[ $E->{cy} ]);
    $E->{cx} = $len if $E->{cx} > $len;
    $E->{top} = 0 if $E->{top} < 0;
    return;
}

sub ensure_cursor_visible {
    my ($E) = @_;
    my $text_h = ($E->{rows} // 24) - 1;
    $text_h = 1 if $text_h < 1;

    if ($E->{cy} < $E->{top}) {
        $E->{top} = $E->{cy};
    } elsif ($E->{cy} >= $E->{top} + $text_h) {
        $E->{top} = $E->{cy} - $text_h + 1;
    }

    my $max_top = @{$E->{lines}} - $text_h;
    $max_top = 0 if $max_top < 0;
    $E->{top} = 0 if $E->{top} < 0;
    $E->{top} = $max_top if $E->{top} > $max_top;
    return;
}

# ---- Undo (single-level, insert burst) ----
sub undo_take {
    my ($E) = @_;
    $E->{undo} = {
        lines  => [ @{$E->{lines}} ],
        cx     => $E->{cx},
        cy     => $E->{cy},
        top    => $E->{top},
        want_x => $E->{want_x},
        dirty  => $E->{dirty},
    };
    return;
}

sub undo_save {
    my ($E) = @_;
    if ($E->{mode} eq 'INSERT') {
        return if $E->{insert_burst};
        undo_take($E);
        $E->{insert_burst} = 1;
    } else {
        undo_take($E);
    }
    return;
}

sub undo_restore {
    my ($E) = @_;
    return 0 if !$E->{undo};
    my $U = $E->{undo};
    $E->{lines}  = [ @{$U->{lines}} ];
    $E->{cx}     = $U->{cx};
    $E->{cy}     = $U->{cy};
    $E->{top}    = $U->{top};
    $E->{want_x} = $U->{want_x};
    $E->{dirty}  = $U->{dirty};
    $E->{mode}   = 'NORMAL';
    $E->{pending} = undef;
    $E->{undo}   = undef;
    $E->{insert_burst} = 0;
    clamp_cursor($E);
    ensure_cursor_visible($E);
    return 1;
}

# ---- Movement ----
sub move_left {
    my ($E) = @_;
    if ($E->{cx} > 0) {
        $E->{cx}--;
    } elsif ($E->{cy} > 0) {
        $E->{cy}--;
        $E->{cx} = length($E->{lines}[ $E->{cy} ]);
    }
    $E->{want_x} = $E->{cx};
    return;
}

sub move_right {
    my ($E) = @_;
    my $len = _line_len($E);
    if ($E->{cx} < $len) {
        $E->{cx}++;
    } elsif ($E->{cy} < @{$E->{lines}} - 1) {
        $E->{cy}++;
        $E->{cx} = 0;
    }
    $E->{want_x} = $E->{cx};
    return;
}

sub move_up {
    my ($E) = @_;
    return if $E->{cy} <= 0;
    $E->{cy}--;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    return;
}

sub move_down {
    my ($E) = @_;
    return if $E->{cy} >= @{$E->{lines}} - 1;
    $E->{cy}++;
    my $len = _line_len($E);
    my $wx  = $E->{want_x} // $E->{cx};
    $E->{cx} = ($wx < $len) ? $wx : $len;
    return;
}

sub move_bol { my ($E)=@_; $E->{cx}=0; $E->{want_x}=0; return; }
sub move_eol { my ($E)=@_; $E->{cx}=_line_len($E); $E->{want_x}=$E->{cx}; return; }

sub goto_bof {
    my ($E)=@_;
    $E->{cy}=0; $E->{cx}=0; $E->{want_x}=0; $E->{top}=0;
    return;
}

sub goto_eof {
    my ($E)=@_;
    $E->{cy} = @{$E->{lines}} - 1;
    $E->{cx} = 0;
    $E->{want_x} = 0;
    return;
}

# ---- Insert/Editing primitives ----
sub enter_insert {
    my ($E, $where) = @_;
    $E->{pending} = undef;
    $E->{insert_burst} = 0;
    if (($where // '') eq 'after') {
        my $len = _line_len($E);
        $E->{cx}++ if $E->{cx} < $len;
    }
    $E->{mode} = 'INSERT';
    return;
}

sub leave_insert {
    my ($E) = @_;
    $E->{mode} = 'NORMAL';
    $E->{pending} = undef;
    $E->{insert_burst} = 0;
    return;
}

sub insert_char {
    my ($E, $ch) = @_;
    my $line = $E->{lines}[ $E->{cy} ];
    substr($line, $E->{cx}, 0) = $ch;
    $E->{lines}[ $E->{cy} ] = $line;
    $E->{cx}++;
    $E->{want_x} = $E->{cx};
    $E->{dirty} = 1;
    return;
}

sub insert_newline {
    my ($E) = @_;
    my $line = $E->{lines}[ $E->{cy} ];
    my $left  = substr($line, 0, $E->{cx});
    my $right = substr($line, $E->{cx});
    $E->{lines}[ $E->{cy} ] = $left;
    splice @{$E->{lines}}, $E->{cy} + 1, 0, $right;
    $E->{cy}++;
    $E->{cx} = 0;
    $E->{want_x} = 0;
    $E->{dirty} = 1;
    return;
}

sub backspace {
    my ($E) = @_;
    return if $E->{cy} == 0 && $E->{cx} == 0;

    if ($E->{cx} > 0) {
        my $line = $E->{lines}[ $E->{cy} ];
        substr($line, $E->{cx}-1, 1) = '';
        $E->{lines}[ $E->{cy} ] = $line;
        $E->{cx}--;
    } else {
        my $prev = $E->{lines}[ $E->{cy} - 1 ];
        my $cur  = $E->{lines}[ $E->{cy} ];
        my $prev_len = length($prev);
        $E->{lines}[ $E->{cy} - 1 ] = $prev . $cur;
        splice @{$E->{lines}}, $E->{cy}, 1;
        $E->{cy}--;
        $E->{cx} = $prev_len;
    }
    $E->{want_x} = $E->{cx};
    $E->{dirty} = 1;
    return;
}

sub delete_char_under {
    my ($E) = @_;
    my $line = $E->{lines}[ $E->{cy} ];
    return 0 if $E->{cx} >= length($line);
    substr($line, $E->{cx}, 1) = '';
    $E->{lines}[ $E->{cy} ] = $line;
    $E->{dirty} = 1;
    return 1;
}

sub yank_line {
    my ($E) = @_;
    $E->{yank_line} = $E->{lines}[ $E->{cy} ];
    $E->{has_yank}  = 1;
    return;
}

sub delete_line {
    my ($E) = @_;
    yank_line($E);
    splice @{$E->{lines}}, $E->{cy}, 1;

    if (!@{$E->{lines}}) {
        $E->{lines} = [''];
        $E->{cy}=0; $E->{cx}=0;
    } else {
        $E->{cy} = @{$E->{lines}} - 1 if $E->{cy} > @{$E->{lines}} - 1;
        my $len = _line_len($E);
        $E->{cx} = $len if $E->{cx} > $len;
    }
    $E->{want_x} = $E->{cx};
    $E->{dirty} = 1;
    return;
}

sub paste_line_below {
    my ($E) = @_;
    return 0 if !$E->{has_yank};
    splice @{$E->{lines}}, $E->{cy} + 1, 0, $E->{yank_line};
    $E->{cy}++;
    $E->{cx}=0;
    $E->{want_x}=0;
    $E->{dirty}=1;
    return 1;
}

sub open_line_below {
    my ($E)=@_;
    splice @{$E->{lines}}, $E->{cy}+1, 0, '';
    $E->{cy}++; $E->{cx}=0; $E->{want_x}=0;
    $E->{dirty}=1;
    enter_insert($E,'before');
    return;
}

sub open_line_above {
    my ($E)=@_;
    splice @{$E->{lines}}, $E->{cy}, 0, '';
    $E->{cx}=0; $E->{want_x}=0;
    $E->{dirty}=1;
    enter_insert($E,'before');
    return;
}

# ---- Search (literal, no wrap) ----
sub search_from {
    my ($E, $pat, %opt) = @_;
    return 0 if !defined($pat) || $pat eq '';

    my $start_after = $opt{start_after_cursor} // 1;

    my $cy = $E->{cy};
    my $cx = $E->{cx} + ($start_after ? 1 : 0);

    # current line from cx
    my $line = $E->{lines}[$cy];
    my $pos = index($line, $pat, $cx);
    if ($pos >= 0) {
        $E->{cy} = $cy; $E->{cx} = $pos; $E->{want_x} = $pos;
        return 1;
    }

    # subsequent lines
    for (my $i = $cy + 1; $i < @{$E->{lines}}; $i++) {
        my $p = index($E->{lines}[$i], $pat, 0);
        if ($p >= 0) {
            $E->{cy} = $i; $E->{cx} = $p; $E->{want_x} = $p;
            return 1;
        }
    }
    return 0;
}

sub set_last_search {
    my ($E, $pat) = @_;
    $E->{last_search} = $pat;
    $E->{has_search}  = 1;
    return;
}

sub search_next {
    my ($E) = @_;
    return 0 if !$E->{has_search};
    return search_from($E, $E->{last_search}, start_after_cursor => 1);
}

# ----------------------------
# App/UI section (not unit-tested)
# ----------------------------
package Viedit::App;
use strict;
use warnings;

# UI code goes here: raw mode, key decoding, full redraw render, prompt, save/load, dispatch.

sub main {
    my (@argv) = @_;
    # placeholder so tests can load file
    print "UI not implemented yet\n" unless caller;
    return 0;
}

# Run app only when executed directly.
unless (caller) { exit main(@ARGV) }

\ ================================================================
\ TRUNDLERS  -  Mode 1 edition
\ An original game for the BBC Micro Model B (Mode 1, 320x256, 4 colours)
\
\ Build with BeebAsm:
\   beebasm -i trundlers1.asm -do trundlers1.ssd -boot TRUNDLE -opt 3
\
\ Keys:  Z / X or cursor left/right   move pointer
\        : / / or cursor up/down      move pointer
\        1 = stop-sign   2 = tunneller   3 = plank-layer
\        4 = umbrella (works while falling too)
\        SPACE or RETURN               give job to Trundler under pointer
\        Q                             give up on this level
\ ================================================================

OSRDCH = &FFE0
OSWRCH = &FFEE
OSBYTE = &FFF4
OSWORD = &FFF1

MAXT      = 20      \ Trundlers per level (one slot each)
SPAWNRATE = 30      \ updates between arrivals
SPLAT     = 64      \ fall more rows than this and a Trundler pops
DEATHY    = 226     \ falling past this row = lost
NJOBS     = 4
NLEVELS   = 10
PLANKS    = 12      \ planks per plank-layer
PLANK     = &0F     \ red: solid, and diggable
STONE     = &F0     \ solid yellow bytes are stone: can't be dug

\ tstate values
ST_NONE = 0 : ST_WALK = 1 : ST_FALL = 2 : ST_HOME = 3
ST_STOP = 4 : ST_DIG  = 5 : ST_BUILD = 6

\ Screen notes (Mode 1): 80 byte columns x 256 pixel rows, 4 pixels
\ per byte. Pixel n of a byte has its high colour bit in bit 7-n and its
\ low bit in bit 3-n. Default palette: 0 black, 1 red, 2 yellow, 3 white.
\ The game works on the same 80-column byte grid as the Mode 2 version.
\
\ Collision does not read the screen: a bitmap holds one bit per byte
\ cell (80 x 232), so Trundlers can stay on screen while the logic runs.
\ Sprites are drawn with a mask and save the background under them.
\ Each update, any Trundler that touches no other is taken off and put
\ back straight away, top of the screen first, so the beam rarely
\ catches one missing. Only Trundlers that overlap are done as a group.
\
\ Memory: &0E00-&18FF is normally the disc system's workspace. The game
\ never uses the disc after loading, so it borrows that space for the
\ collision bitmap, background buffers and mask table. BREAK restores it.
BITMAP  = &0E00     \ 232 rows x 10 bytes = &910 bytes
SAVEBUF = &1710     \ 20 Trundlers x 12 bytes
MASKTAB = &1800     \ 256 bytes
\ Screen address tables live in buffers the game never uses:
\ &0900-&0AFF (RS423/cassette buffers) and &0C00 (user-defined characters).
rowlo   = &0900
rowhi   = &0A00
collo   = &0C00
colhi   = &0C50

\ ---------------- zero page ----------------
ORG &70
.ptr    SKIP 2
.sptr   SKIP 2
.lvp    SKIP 2
.cx     SKIP 1
.cy     SKIP 1
.tmp    SKIP 1
.tmp2   SKIP 1
.idx    SKIP 1
.cnt    SKIP 1
.rx     SKIP 1
.rw     SKIP 1
.rh     SKIP 1
.pat0   SKIP 1
.pat1   SKIP 1
.bufi   SKIP 1
.kk     SKIP 1
.hh     SKIP 1
.fx     SKIP 1
.steps  SKIP 1
.frame  SKIP 1
.ptr2   SKIP 2
.wcol   SKIP 1
.wrow   SKIP 1
.wval   SKIP 1

ORG &1900
GUARD &3000

\ ================================================================
.start
    LDA #229 : LDX #1 : LDY #0 : JSR OSBYTE   \ ESCAPE does nothing
    JSR maketables
.titleloop
    JSR titlescreen
    LDA #0 : STA lev

\ ---------------- start a level ----------------
.startlevel
    \ title card
    LDX #LO(initvdu) : LDY #HI(initvdu) : JSR prstr
    LDX #LO(msglev) : LDY #HI(msglev) : JSR prstr
    LDA lev : CLC : ADC #1 : JSR print2
    LDX lev
    LDA namelo,X : PHA : LDA namehi,X : TAY : PLA : TAX : JSR prstr
    JSR loadheader
    LDX #LO(msgneed) : LDY #HI(msgneed) : JSR prstr
    LDA need : JSR print2
    LDX #LO(msgof) : LDY #HI(msgof) : JSR prstr
    LDX #LO(msgspace) : LDY #HI(msgspace) : JSR prstr
    JSR waitspace

    \ play field
    LDX #LO(initvdu) : LDY #HI(initvdu) : JSR prstr
    JSR clearbitmap
    JSR drawlevel
    JSR drawdoors
    JSR drawlogo
    LDX #MAXT-1
    LDA #0
.sl1
    STA tstate,X : STA tdrawn,X
    STA ovl,X
    TXA : STA order,X : LDA #0     \ redraw order starts 0..19
    DEX : BPL sl1
    STA spawned : STA saved : STA lost : STA frame
    STA job : STA lastfire : STA giveup
    STA ndrawn : STA curhit
    STA curdrawn
    LDA #1 : STA stimer : STA dirty
    LDA #40 : STA curx
    LDA #120 : STA cury
    JSR status

\ ---------------- main loop ----------------
.mainloop
    LDA #19 : JSR OSBYTE          \ wait for vertical sync
    JSR redraw                    \ move every sprite while the beam is low
    JSR input
    JSR spawn
    JSR updateall                 \ sprites stay visible during this
    JSR sortorder                 \ top-most first for the next redraw
    JSR overlaps                  \ which Trundlers touch each other
    INC frame
    LDA dirty : BEQ ml6
    JSR status
.ml6
    LDA giveup : BNE ml10
    \ over when all have arrived and none are walking, falling or digging
    LDA spawned : CMP #MAXT : BNE ml9
    LDX #MAXT-1
.ml7
    LDA tstate,X
    CMP #ST_WALK : BEQ ml9
    CMP #ST_FALL : BEQ ml9
    CMP #ST_DIG : BEQ ml9
    CMP #ST_BUILD : BEQ ml9
    DEX : BPL ml7
.ml10
    JMP levelover
.ml9
    LDA #19 : JSR OSBYTE          \ 25 game updates a second
    JMP mainloop

.levelover
    JSR status
    LDA saved : CMP need : BCS lv1
    LDX #LO(msgfail) : LDY #HI(msgfail) : JSR prstr
    JMP lv3
.lv1
    LDX #LO(msgwin) : LDY #HI(msgwin) : JSR prstr
    INC lev
    LDA lev : CMP #NLEVELS : BNE lv3
    LDX #LO(msgall) : LDY #HI(msgall) : JSR prstr
    LDX #LO(msgspace2) : LDY #HI(msgspace2) : JSR prstr
    JSR waitspace
    JMP titleloop
.lv3
    LDX #LO(msgspace2) : LDY #HI(msgspace2) : JSR prstr
    JSR waitspace
    JMP startlevel

\ Mode 7 title page; RETURN to play
.titlescreen
    LDX #LO(title7) : LDY #HI(title7) : JSR prstr
    LDA #15 : LDX #0 : JSR OSBYTE
.ts1
    JSR OSRDCH
    CMP #13 : BNE ts1
    RTS

.waitspace
    LDA #15 : LDX #0 : JSR OSBYTE  \ flush the keyboard buffer
.ws1
    JSR OSRDCH
    CMP #32 : BNE ws1
    RTS

\ copy the level header into variables, leave lvp at its rectangles
.loadheader
    LDX lev
    LDA levlo,X : STA lvp
    LDA levhi,X : STA lvp+1
    LDY #0
    LDA (lvp),Y : STA entx : INY
    LDA (lvp),Y : STA enty : INY
    LDA (lvp),Y : STA exitx : INY
    LDA (lvp),Y : STA exitfl : INY
    LDA (lvp),Y : STA need : INY
    LDX #0
.lh1
    LDA (lvp),Y : STA jobcnt,X : INY
    INX : CPX #4 : BNE lh1
    TYA : CLC : ADC lvp : STA lvp
    BCC lh2
    INC lvp+1
.lh2
    LDA lvp : STA rectlo           \ remembered for the stone test
    LDA lvp+1 : STA recthi
    RTS

\ ---------------- keyboard ----------------
\ X = INKEY code + 256. Returns NE if that key is held down.
.key
    LDA #&81 : LDY #&FF : JSR OSBYTE
    TXA
    RTS

KEY_Z = &9E : KEY_X = &BD : KEY_COLON = &B7 : KEY_SLASH = &97
KEY_LEFT = &E6 : KEY_RIGHT = &86 : KEY_UP = &C6 : KEY_DOWN = &D6
KEY_SPACE = &9D : KEY_RETURN = &B6 : KEY_Q = &EF
KEY_1 = &CF : KEY_2 = &CE : KEY_3 = &EE : KEY_4 = &ED

.input
    LDX #KEY_Z : JSR key : BNE in1
    LDX #KEY_LEFT : JSR key : BEQ in2
.in1
    LDA curx : CMP #2 : BEQ in2
    DEC curx
.in2
    LDX #KEY_X : JSR key : BNE in3
    LDX #KEY_RIGHT : JSR key : BEQ in4
.in3
    LDA curx : CMP #77 : BEQ in4
    INC curx
.in4
    LDX #KEY_COLON : JSR key : BNE in5
    LDX #KEY_UP : JSR key : BEQ in6
.in5
    LDA cury : CMP #6 : BCC in6
    DEC cury : DEC cury
.in6
    LDX #KEY_SLASH : JSR key : BNE in7
    LDX #KEY_DOWN : JSR key : BEQ in8
.in7
    LDA cury : CMP #220 : BCS in8
    INC cury : INC cury
.in8
    \ job selection keys
    LDA #0 : STA cnt
.in9
    LDX cnt : LDA jobkeys,X : TAX : JSR key : BEQ in10
    LDA cnt : STA job
    LDA #1 : STA dirty
.in10
    INC cnt : LDA cnt : CMP #NJOBS : BNE in9
    \ give up
    LDX #KEY_Q : JSR key : BEQ in11
    LDA #1 : STA giveup
.in11
    \ fire, only on the moment it is pressed
    LDX #KEY_SPACE : JSR key : BNE in12
    LDX #KEY_RETURN : JSR key
.in12
    TAX
    LDA lastfire : STX lastfire
    BNE in13                       \ was already held
    CPX #0 : BEQ in13
    JMP assign
.in13
    RTS

.jobkeys EQUB KEY_1, KEY_2, KEY_3, KEY_4

\ give the selected job to a walking Trundler under the pointer
.assign
    LDX job : LDA jobcnt,X : BEQ as9
    LDX #0
.as1
    LDA job : CMP #3 : BNE as0
    LDA tfloat,X : BNE as2         \ umbrella: walking or falling,
    LDA tstate,X : CMP #ST_FALL    \ and not already carrying one
    BEQ as3
.as0
    LDA tstate,X : CMP #ST_WALK : BNE as2
.as3
    LDA curx : SEC : SBC tx,X : CLC : ADC #1 : CMP #4 : BCS as2
    LDA cury : SEC : SBC ty,X : CLC : ADC #2 : CMP #10 : BCS as2
    \ found one
    LDA job : CMP #3 : BNE as4
    LDA #1 : STA tfloat,X
    JMP as5
.as4
    CLC : ADC #ST_STOP : STA tstate,X
    LDA #PLANKS : STA tcount,X
.as5
    LDY job : LDA jobcnt,Y : SEC : SBC #1 : STA jobcnt,Y
    LDA #1 : STA dirty
    RTS
.as2
    INX : CPX #MAXT : BNE as1
.as9
    RTS

\ ---------------- spawning ----------------
.spawn
    LDA spawned : CMP #MAXT : BEQ sp9
    DEC stimer : BNE sp9
    LDA #SPAWNRATE : STA stimer
    LDX spawned
    LDA entx : STA tx,X
    LDA enty : STA ty,X
    LDA #0 : STA tdir,X : STA tfall,X : STA tfloat,X
    LDA #ST_FALL : STA tstate,X    \ arrive falling
    INC spawned
    LDA #1 : STA dirty
.sp9
    RTS

\ ---------------- per-Trundler logic ----------------
.updateall
    LDX #0
.ua1
    STX idx
    LDA tstate,X
    CMP #ST_WALK : BNE ua2
    JSR walk
    JMP ua5
.ua2
    CMP #ST_FALL : BNE ua3
    JSR fall
    JMP ua5
.ua3
    CMP #ST_STOP : BNE ua4
    JSR stopsign
    JMP ua5
.ua4
    CMP #ST_DIG : BNE ua6
    JSR dig
    JMP ua5
.ua6
    CMP #ST_BUILD : BNE ua5
    JSR build
.ua5
    LDX idx : INX : CPX #MAXT : BNE ua1
    RTS

.walk
    LDA frame : AND #1 : BEQ wk0   \ step on every other update
    RTS
.wk0
    JSR onground : BNE wk1
.startfall
    LDX idx                        \ nothing underfoot: start falling
    LDA #ST_FALL : STA tstate,X
    LDA #0 : STA tfall,X
    RTS
.wk1
    LDX idx                        \ fx = column just in front
    LDA tdir,X : BNE wk2
    LDA tx,X : CLC : ADC #2
    JMP wk3
.wk2
    LDA tx,X : SEC : SBC #1        \ 0-1 = 255, which counts as wall
.wk3
    STA fx
    JSR blockcheck : BNE turn
    \ how high is the ground ahead? up to 4 rows can be climbed
    LDA #0 : STA hh
.wk4
    LDX idx
    LDA ty,X : CLC : ADC #5 : SEC : SBC hh : TAY
    LDX fx : JSR solid : BEQ wk5
    INC hh : LDA hh : CMP #5 : BNE wk4
    JMP turn                       \ too high: it's a wall
.wk5
    \ head room above that step?
    LDA #0 : STA kk
.wk6
    LDX idx
    LDA ty,X : SEC : SBC hh : CLC : ADC kk : TAY
    LDX fx : JSR solid : BNE turn
    INC kk : LDA kk : CMP #5 : BNE wk6
    \ step forward (and up)
    LDX idx
    LDA tdir,X : BNE wk7
    INC tx,X
    JMP wk8
.wk7
    DEC tx,X
.wk8
    LDA ty,X : SEC : SBC hh : STA ty,X
    \ follow the ground down slopes of up to 3 rows
    LDA #3 : STA steps
.wk9
    JSR onground : BNE wk10
    LDX idx : INC ty,X
    DEC steps : BNE wk9
.wk10
    JMP checkexit

.turn
    LDX idx
    LDA tdir,X : EOR #1 : STA tdir,X
    RTS

\ NE if a stop-sign stands in column fx at about our height
.blockcheck
    LDX #MAXT-1
.bc1
    LDA tstate,X : CMP #ST_STOP : BNE bc2
    LDA fx : SEC : SBC tx,X : CMP #2 : BCS bc2
    LDY idx
    LDA ty,Y : SEC : SBC ty,X : CLC : ADC #5 : CMP #11 : BCS bc2
    LDA #1
    RTS
.bc2
    DEX : BPL bc1
    LDA #0
    RTS

\ a stop-sign stays put unless the ground goes from under it
.stopsign
    JSR onground : BNE sg1
    JMP startfall
.sg1
    RTS

\ a tunneller digs straight down through earth, one row at a time
.dig
    LDA frame : AND #1 : BEQ dg0
    RTS
.dg0
    LDX idx
    LDA ty,X : CLC : ADC #6 : STA wrow
    LDA tx,X : STA wcol
    LDX wcol : LDY wrow : JSR isstone : BNE dgstone
    LDX wcol : INX : LDY wrow : JSR isstone : BNE dgstone
    LDX wcol : LDY wrow : JSR solid : BNE dg1
    LDX wcol : INX : LDY wrow : JSR solid : BNE dg1
    JMP startfall                  \ dug right through
.dg1
    LDA #0 : STA wval
    JSR terrainwrite
    INC wcol
    JSR terrainwrite
    LDX idx : INC ty,X
    RTS
.dgstone
    LDX idx
    LDA #ST_WALK : STA tstate,X
    RTS

.build
    LDA frame : AND #1 : BEQ bd0
    RTS
.bd0
    LDX idx
    LDA tcount,X : BNE bd0a
    JMP bdstop                     \ out of planks
.bd0a
    LDA tdir,X : BNE bd1
    LDA tx,X : CLC : ADC #2
    JMP bd2
.bd1
    LDA tx,X : SEC : SBC #1
.bd2
    STA fx
    CMP #80 : BCC bd2a
    JMP bdstop                     \ screen edge
.bd2a
    \ need clear space in front, rows y-2 to y+3
    LDA #0 : STA kk
.bd3
    LDX idx
    LDA ty,X : SEC : SBC #2 : CLC : ADC kk : TAY
    LDX fx : JSR solid : BEQ bd3a
    JMP bdstop
.bd3a
    INC kk : LDA kk : CMP #6 : BNE bd3
    \ lay a plank 2 rows deep at feet level in front, then step onto it
    LDA fx : STA wcol
    LDA #PLANK : STA wval
    LDX idx : LDA ty,X : CLC : ADC #4 : STA wrow
    JSR terrainwrite
    INC wrow
    JSR terrainwrite
    LDX idx
    LDA tdir,X : BNE bd4
    INC tx,X
    JMP bd5
.bd4
    DEC tx,X
.bd5
    DEC ty,X : DEC ty,X
    DEC tcount,X
    RTS
.bdstop
    LDX idx
    LDA #ST_WALK : STA tstate,X
    RTS

.fall
    LDX idx
    LDA tfloat,X : BEQ fl0
    \ umbrella: drift down one row per update, never splat
    JSR onground : BNE land
    LDX idx
    INC ty,X
    LDA #0 : STA tfall,X
    LDA ty,X : CMP #DEATHY : BCS gone
    RTS
.fl0
    LDA #2 : STA steps             \ fall 2 rows per update
.fl1
    JSR onground : BNE land
    LDX idx
    INC ty,X : INC tfall,X
    LDA ty,X : CMP #DEATHY : BCS gone
    DEC steps : BNE fl1
    RTS
.land
    LDX idx
    LDA tfall,X : CMP #SPLAT : BCS gone
    LDA #ST_WALK : STA tstate,X
    JMP checkexit
.gone
    LDX idx
    LDA #ST_NONE : STA tstate,X
    INC lost
    LDA #1 : STA dirty
    RTS

.checkexit
    LDX idx
    LDA tx,X : SEC : SBC exitx : CMP #3 : BCS ce1
    LDA exitfl : SEC : SBC #10 : STA tmp
    LDA ty,X : CMP tmp : BCC ce1
    LDA #ST_HOME : STA tstate,X
    INC saved
    LDA #1 : STA dirty
.ce1
    RTS

\ NE if there is solid ground under either column of Trundler idx
.onground
    LDX idx
    LDA ty,X : CLC : ADC #6 : STA tmp
    LDA tx,X : TAX
    LDY tmp : JSR solid : BNE og1
    LDX idx
    LDA tx,X : TAX : INX
    LDY tmp : JSR solid
.og1
    RTS

\ X = byte column, Y = pixel row. Returns NE if solid.
.solid
    CPX #80 : BCS sd1              \ off either side = wall
    CPY #232 : BCS sd2
    JSR bitaddr
    LDY #0 : LDA (ptr2),Y : AND bitmask,X
    RTS
.sd1
    LDA #1
    RTS
.sd2
    LDA #0
    RTS

\ ptr2 = bitmap byte for column X, row Y (Y*10 + X/8); X = bit number
.bitaddr
    LDA #0 : STA ptr2+1
    TYA : STA ptr2
    ASL A : ROL ptr2+1
    ASL A : ROL ptr2+1             \ Y*4
    CLC : ADC ptr2 : STA ptr2
    LDA ptr2+1 : ADC #0 : STA ptr2+1   \ Y*5
    ASL ptr2 : ROL ptr2+1          \ Y*10
    TXA : LSR A : LSR A : LSR A
    CLC : ADC ptr2 : STA ptr2
    LDA ptr2+1 : ADC #HI(BITMAP) : STA ptr2+1
    TXA : AND #7 : TAX
    RTS

.bitmask EQUB &80,&40,&20,&10,&08,&04,&02,&01

\ NE if column X, row Y is stone: solid, and inside one of the level's
\ stone rectangles. (Reading the screen would be fooled by sprites or
\ the pointer drawn on top.)
.isstone
    STX tmp : STY tmp2
    JSR solid : BEQ is9
    LDA rectlo : STA ptr2
    LDA recthi : STA ptr2+1
.is1
    LDY #0 : LDA (ptr2),Y : CMP #&FF : BEQ is8
    LDY #4 : LDA (ptr2),Y : CMP #STONE : BNE is7
    LDA tmp : SEC : LDY #0 : SBC (ptr2),Y : LDY #2 : CMP (ptr2),Y : BCS is7
    LDA tmp2 : SEC : LDY #1 : SBC (ptr2),Y : LDY #3 : CMP (ptr2),Y : BCS is7
    LDA #1
    RTS
.is7
    CLC : LDA ptr2 : ADC #6 : STA ptr2
    BCC is1
    INC ptr2+1
    JMP is1
.is8
    LDA #0
.is9
    RTS

\ Change one terrain byte: wcol, wrow, wval (0 = dug away).
\ Updates the bitmap, any background buffer of a Trundler drawn over
\ it, and the screen (allowing for the pointer if it is on top).
.terrainwrite
    LDX wcol : LDY wrow : JSR bitaddr
    LDY #0 : LDA (ptr2),Y
    ORA bitmask,X
    LDY wval : BNE tw1
    EOR bitmask,X
.tw1
    LDY #0 : STA (ptr2),Y
    LDA #0 : STA twcov
    LDX #MAXT-1
.tw2
    LDA tdrawn,X : BEQ tw4
    LDA wcol : SEC : SBC dx,X : CMP #2 : BCS tw4
    STA tmp
    LDA wrow : SEC : SBC dy,X : CMP #6 : BCS tw4
    ASL A : ORA tmp : STA tmp      \ row*2 + column within the sprite
    TXA : ASL A : ASL A : STA tmp2
    ASL A : CLC : ADC tmp2         \ slot*12
    CLC : ADC tmp : TAY
    LDA wval : STA SAVEBUF,Y
    LDA #1 : STA twcov
.tw4
    DEX : BPL tw2
    LDA twcov : BNE tw9            \ hidden: shows at that Trundler's next redraw
    LDA wval : STA twv
    LDA curdrawn : BEQ tw7
    LDX #8
.tw5
    LDA dcurx : CLC : ADC curdx,X : CMP wcol : BNE tw6
    LDA dcury : CLC : ADC curdy,X : CMP wrow : BNE tw6
    LDA twv : EOR curbyte,X : STA twv
.tw6
    DEX : BPL tw5
.tw7
    LDX wcol : LDY wrow : JSR calc
    LDY #0 : LDA twv : STA (ptr),Y
.tw9
    RTS

.clearbitmap                       \ also clears SAVEBUF, unused at level start
    LDA #0 : TAY
    LDX #10
.cb1
    STA BITMAP,Y
    INY : BNE cb1
    INC cb1+2                      \ next page
    DEX : BNE cb1
    LDA #HI(BITMAP) : STA cb1+2
    RTS

\ ptr = screen address of byte column X, pixel row Y
.calc
    CLC
    LDA rowlo,Y : ADC collo,X : STA ptr
    LDA rowhi,Y : ADC colhi,X : STA ptr+1
    RTS

\ ---------------- sprites ----------------
.redraw
    \ last update's draw list becomes the one to erase from
    LDX ndrawn : STX nprev
.rwc
    DEX : BMI rwc2
    LDA drawlist,X : STA prevlist,X
    JMP rwc
.rwc2
    LDA #0 : STA ndrawn
    \ pointer: leave it alone unless it moved or touches a Trundler
    LDA curdrawn : BEQ rw1
    LDA curhit : BNE rw0
    LDA curx : CMP dcurx : BNE rw0
    LDA cury : CMP dcury : BEQ rw2
.rw0
    LDA dcurx : STA cx : LDA dcury : STA cy
    JSR cursoreor
    LDA #0 : STA curdrawn
.rw1
    LDA curhit : BNE rw2           \ goes back on at the end
    JSR curon
.rw2
    \ top of the screen first. A Trundler touching nothing goes straight
    \ off and on; a group that overlaps is done together when its first
    \ member comes up, so the work still follows the beam down.
    LDA #0 : STA rk
.rw3
    LDY rk : LDX order,Y : STX idx
    LDA ovl,X : BNE rw4
    JSR eraseslot
    JSR drawslot
    JMP rw5
.rw4
    LDA grp,X : TAY
    LDA gdone,Y : BNE rw5
    LDA #1 : STA gdone,Y
    STY curgrp
    JSR dogroup
.rw5
    INC rk : LDA rk : CMP #MAXT : BNE rw3
    LDA curdrawn : BNE rw10
    JSR curon
.rw10
    RTS

.dogroup                           \ all of group curgrp: off in reverse, then on
    LDX nprev
.gp1
    DEX : BMI gp3
    STX gk
    LDA prevlist,X : TAX
    LDA ovl,X : BEQ gp2
    LDA grp,X : CMP curgrp : BNE gp2
    STX idx : JSR eraseslot
.gp2
    LDX gk
    JMP gp1
.gp3
    LDA #0 : STA gk
.gp4
    LDY gk : LDX order,Y
    LDA ovl,X : BEQ gp5
    LDA grp,X : CMP curgrp : BNE gp5
    STX idx : JSR drawslot
.gp5
    INC gk : LDA gk : CMP #MAXT : BNE gp4
    RTS

.curon
    LDA curx : STA dcurx : STA cx
    LDA cury : STA dcury : STA cy
    JSR cursoreor
    LDA #1 : STA curdrawn
    RTS

\ take slot idx off the screen if it is drawn
.eraseslot
    LDX idx : LDA tdrawn,X : BEQ es9
    LDA dx,X : STA cx : LDA dy,X : STA cy
    JSR restore
    LDX idx : LDA #0 : STA tdrawn,X
.es9
    RTS

\ draw slot idx if it is out on the level, and note the drawing order
.drawslot
    LDX idx
    LDA tstate,X : BEQ dw9
    CMP #ST_HOME : BEQ dw9
    JSR pickspr
    LDX idx
    TYA : STA dspr,X
    JSR setspr
    LDA tx,X : STA dx,X : STA cx
    LDA ty,X : STA dy,X : STA cy
    JSR drawsave
    LDX idx : LDA #1 : STA tdrawn,X
    LDY ndrawn : TXA : STA drawlist,Y
    INC ndrawn
.dw9
    RTS

.bufoffset                         \ bufi = idx * 12
    LDA idx : ASL A : ASL A : STA tmp
    ASL A : CLC : ADC tmp : STA bufi
    RTS

\ draw sprite sptr at (cx, cy) through its mask, saving the background
.drawsave
    JSR bufoffset
    LDA #0 : STA kk
.dv1
    LDX cx : LDY cy : JSR calc
    LDY #0 : JSR plotm
    LDY #8 : JSR plotm
    INC cy
    LDA kk : CMP #12 : BNE dv1
    RTS

.plotm
    STY tmp2
    LDA (ptr),Y
    LDX bufi : STA SAVEBUF,X : INC bufi
    STA cnt
    LDY kk : LDA (sptr),Y : INC kk
    TAX
    LDA MASKTAB,X : EOR #&FF : AND cnt : STA cnt
    TXA : ORA cnt
    LDY tmp2 : STA (ptr),Y
    RTS

\ put back the saved background for slot idx at (cx, cy)
.restore
    JSR bufoffset
    LDA #6 : STA cnt
.rs1
    LDX cx : LDY cy : JSR calc
    LDX bufi
    LDA SAVEBUF,X : LDY #0 : STA (ptr),Y
    LDA SAVEBUF+1,X : LDY #8 : STA (ptr),Y
    INX : INX : STX bufi
    INC cy
    DEC cnt : BNE rs1
    RTS

\ pointer: a white cross EORed at (cx, cy)
.cursoreor
    LDX #8
.cr1
    STX kk
    LDA cx : CLC : ADC curdx,X : STA tmp
    LDA cy : CLC : ADC curdy,X : TAY
    LDX tmp : JSR calc
    LDX kk
    LDY #0 : LDA curbyte,X : EOR (ptr),Y : STA (ptr),Y
    DEX : BPL cr1
    RTS

.curdx   EQUB 0,0,0,0,0,0, &FF,0,1
.curdy   EQUB &FC,&FD,&FE,2,3,4, 0,0,0
.curbyte EQUB &88,&88,&88,&88,&88,&88, &FF,&77,&FF

\ Work out, for the next redraw, which Trundlers overlap another one
\ (old or new position) and whether the pointer touches any of them.
.overlaps
    LDX #MAXT-1
.ov1
    LDA #0 : STA ovl,X : STA bxr,X : STA byb,X : STA gdone,X
    TXA : STA grp,X                \ each starts in its own group
    LDA #255 : STA bxl,X : STA byt,X  \ empty box
    LDA tdrawn,X : BEQ ov2
    LDA dx,X : STA bxl,X : STA bxr,X
    LDA dy,X : STA byt,X : STA byb,X
.ov2
    LDA tstate,X : BEQ ov6
    CMP #ST_HOME : BEQ ov6
    LDA tx,X : CMP bxl,X : BCS ov3
    STA bxl,X
.ov3
    LDA tx,X : CMP bxr,X : BCC ov4
    STA bxr,X
.ov4
    LDA ty,X : CMP byt,X : BCS ov5
    STA byt,X
.ov5
    LDA ty,X : CMP byb,X : BCC ov6
    STA byb,X
.ov6
    DEX : BPL ov1
    \ every pair: boxes are columns bxl..bxr+1, rows byt..byb+5
    LDX #0
.ov7
    LDA bxl,X : CMP #255 : BEQ ov10
    TXA : TAY
.ov8
    INY : CPY #MAXT : BCS ov10
    LDA bxl,Y : CMP #255 : BEQ ov8
    LDA bxr,Y : CLC : ADC #1 : CMP bxl,X : BCC ov8
    LDA bxr,X : CLC : ADC #1 : CMP bxl,Y : BCC ov8
    LDA byb,Y : CLC : ADC #5 : CMP byt,X : BCC ov8
    LDA byb,X : CLC : ADC #5 : CMP byt,Y : BCC ov8
    LDA #1 : STA ovl,X : STA ovl,Y
    \ merge Y's group into X's
    LDA grp,Y : STA gold
    LDA grp,X : STA gnew
    STX gk
    LDX #MAXT-1
.ov9
    LDA grp,X : CMP gold : BNE ov9a
    LDA gnew : STA grp,X
.ov9a
    DEX : BPL ov9
    LDX gk
    JMP ov8
.ov10
    INX : CPX #MAXT : BNE ov7
    \ pointer box covers its old and new place
    LDA curx : CMP dcurx : BCC ov11
    LDA dcurx
.ov11
    SEC : SBC #1 : STA pcl
    LDA curx : CMP dcurx : BCS ov12
    LDA dcurx
.ov12
    CLC : ADC #1 : STA pcr
    LDA cury : CMP dcury : BCC ov13
    LDA dcury
.ov13
    SEC : SBC #4 : STA pct
    LDA cury : CMP dcury : BCS ov14
    LDA dcury
.ov14
    CLC : ADC #4 : STA pcb
    LDA #0 : STA curhit
    LDX #MAXT-1
.ov15
    LDA bxl,X : CMP #255 : BEQ ov16
    LDA pcr : CMP bxl,X : BCC ov16
    LDA bxr,X : CLC : ADC #1 : CMP pcl : BCC ov16
    LDA pcb : CMP byt,X : BCC ov16
    LDA byb,X : CLC : ADC #5 : CMP pct : BCC ov16
    LDA #1 : STA curhit
.ov16
    DEX : BPL ov15
    RTS

\ sort slot numbers by screen row (insertion sort; the order barely
\ changes between updates, so this is quick)
.sortorder
    LDX #MAXT-1
.so0
    LDA tstate,X : BEQ so2
    CMP #ST_HOME : BEQ so2
    LDA ty,X                       \ out on the level: where it will be
    JMP so3
.so2
    LDA tdrawn,X : BEQ so4
    LDA dy,X                       \ only needs erasing
    JMP so3
.so4
    LDA #255                       \ nothing to do
.so3
    STA skey,X
    DEX : BPL so0
    LDX #1
.so5
    STX ii
    LDA order,X : STA icur
    TAY : LDA skey,Y : STA ikey
    STX ij
.so6
    LDX ij : BEQ so7
    LDY order-1,X
    LDA skey,Y : CMP ikey
    BCC so7 : BEQ so7              \ left neighbour is not lower: stop
    TYA : STA order,X              \ shift it right
    DEC ij
    JMP so6
.so7
    LDA icur : STA order,X
    LDX ii : INX : CPX #MAXT : BNE so5
    RTS

.setspr                            \ Y = sprite number
    LDA sprlo,Y : STA sptr
    LDA sprhi,Y : STA sptr+1
    RTS

\ Y = sprite number for slot X
.pickspr
    LDA frame : LSR A : AND #3 : STA tmp   \ walk cycle 0-3
    LDA tstate,X
    CMP #ST_STOP : BNE pk1
    LDY #8
    RTS
.pk1
    CMP #ST_DIG : BNE pk2
    LDA tmp : AND #1 : CLC : ADC #9 : TAY \ 9/10 spade down/up
    RTS
.pk2
    CMP #ST_BUILD : BNE pk3
    LDA tdir,X : CLC : ADC #11 : TAY \ 11 right, 12 left
    RTS
.pk3
    CMP #ST_FALL : BNE pk4
    LDA tfloat,X : BEQ pk4
    LDY #13                         \ umbrella open
    RTS
.pk4
    LDA tdir,X : ASL A : ASL A : ORA tmp  \ dir*4 + step
    TAY
    RTS

\ ---------------- level drawing ----------------
.drawlevel                         \ lvp points at the rectangles
    LDA #1 : STA solidfill
.dl1
    LDY #0 : LDA (lvp),Y
    CMP #&FF : BEQ dl2
    STA rx
    INY : LDA (lvp),Y : STA cy
    INY : LDA (lvp),Y : STA rw
    INY : LDA (lvp),Y : STA rh
    INY : LDA (lvp),Y : STA pat0
    INY : LDA (lvp),Y : STA pat1
    JSR fillrect
    CLC : LDA lvp : ADC #6 : STA lvp
    BCC dl1
    INC lvp+1
    JMP dl1
.dl2
    RTS

\ entrance hatch (blue) and exit arch (cyan) from the level header
.drawdoors
    LDA #0 : STA solidfill         \ scenery: walk-through
    LDA #&F0 : STA pat0            \ yellow, striped
    LDA #&A0 : STA pat1
    LDA entx : SEC : SBC #2 : STA rx
    LDA enty : SEC : SBC #6 : STA cy
    LDA #6 : STA rw : LDA #3 : STA rh
    JSR fillrect
    LDA #1 : STA rw : LDA #7 : STA rh
    JSR fillrect                   \ left post (cy now enty-3)
    LDA rx : CLC : ADC #5 : STA rx
    LDA enty : SEC : SBC #3 : STA cy
    LDA #7 : STA rh
    JSR fillrect                   \ right post

    LDA #&F0 : STA pat0 : STA pat1
    LDA exitx : SEC : SBC #1 : STA rx
    LDA exitfl : SEC : SBC #20 : STA cy
    LDA #6 : STA rw : LDA #3 : STA rh
    JSR fillrect
    LDA #1 : STA rw : LDA #17 : STA rh
    JSR fillrect
    LDA rx : CLC : ADC #5 : STA rx
    LDA exitfl : SEC : SBC #17 : STA cy
    LDA #17 : STA rh
    JMP fillrect

\ fill rw x rh bytes at (rx, cy); pat0 on even rows, pat1 on odd
.fillrect
.fr1
    LDA rx : STA cx
    LDA rw : STA cnt
    LDA cy : AND #1 : BEQ fr2
    LDA pat1
    JMP fr3
.fr2
    LDA pat0
.fr3
    STA tmp
.fr4
    LDX cx : LDY cy : JSR calc
    LDY #0 : LDA tmp : STA (ptr),Y
    LDA solidfill : BEQ fr5
    LDY cy : CPY #232 : BCS fr5
    LDX cx : JSR bitaddr
    LDY #0 : LDA (ptr2),Y : ORA bitmask,X : STA (ptr2),Y
.fr5
    INC cx
    DEC cnt : BNE fr4
    INC cy
    DEC rh : BNE fr1
    RTS

\ ---------------- logo ----------------
\ "TRUNDLERS" in the machine's own font at double size, yellow with a
\ red shadow, along the top of the play area. Not solid.
LOGOX = 42 : LOGOY = 2
.drawlogo
    LDA #LOGOX : STA lx
    LDX #0
.lg1
    STX ii
    LDA logostr,X : CMP #&FF : BEQ lg9
    STA chblk
    LDA #10 : LDX #LO(chblk) : LDY #HI(chblk) : JSR OSWORD   \ read character shape
    LDA #LOGOY+2 : STA ly : LDA #1 : STA lcol : JSR bigglyph
    LDA #LOGOY : STA ly : LDA #2 : STA lcol : JSR bigglyph
    LDA lx : CLC : ADC #4 : STA lx
    LDX ii : INX
    JMP lg1
.lg9
    RTS

\ 8x8 shape at chblk+1 drawn 16x16 at (lx, ly) in colour lcol, lit pixels only
.bigglyph
    LDA #0 : STA gr
.bl1
    LDX gr : LDA chblk+1,X : STA gbits
    LDA lx : STA cx
    LDA #4 : STA kk
.bl2
    LDA #0
    ASL gbits : ROL A
    ASL gbits : ROL A              \ two shape pixels -> 0-3
    TAX : LDA expmask,X : STA tmp2
    BEQ bl4
    LDY lcol : AND colfill,Y : STA tmp
    LDA gr : ASL A : CLC : ADC ly : STA cy
    JSR blput
    INC cy
    JSR blput
.bl4
    INC cx
    DEC kk : BNE bl2
    INC gr : LDA gr : CMP #8 : BNE bl1
    RTS
.blput
    LDX cx : LDY cy : JSR calc
    LDY #0 : LDA tmp2 : EOR #&FF : AND (ptr),Y : ORA tmp : STA (ptr),Y
    RTS

.expmask EQUB &00,&33,&CC,&FF      \ which of the 4 pixels each shape pair covers
.colfill EQUB &00,&0F,&F0,&FF      \ a byte of solid colour 0-3
.logostr EQUS "TRUNDLERS" : EQUB &FF

\ ---------------- text ----------------
\ Status panel in ordinary Mode 1 text, rows 29-31:
\   LEVEL 07 OUT 05 HOME 10 LOST 00 NEED 16
\   1 STOP 01           2 DIG 00
\   3 PLANK 01          4 UMBRELLA 00
.status
    LDA #0 : STA dirty
    LDX #LO(pa1) : LDY #HI(pa1) : JSR prstr
    LDA lev : CLC : ADC #1 : JSR print2
    LDX #LO(pa2) : LDY #HI(pa2) : JSR prstr
    LDA #0 : STA tmp2              \ count Trundlers still out
    LDX #MAXT-1
.st1
    LDA tstate,X : BEQ st2
    CMP #ST_HOME : BEQ st2
    INC tmp2
.st2
    DEX : BPL st1
    LDA tmp2 : JSR print2
    LDX #LO(pa3) : LDY #HI(pa3) : JSR prstr
    LDA saved : JSR print2
    LDX #LO(pa4) : LDY #HI(pa4) : JSR prstr
    LDA lost : JSR print2
    LDX #LO(pa5) : LDY #HI(pa5) : JSR prstr
    LDA need : JSR print2
    LDA #0 : STA cnt2
.st3
    LDA #31 : JSR OSWRCH
    LDX cnt2 : LDA jobx,X : JSR OSWRCH
    LDX cnt2 : LDA joby,X : JSR OSWRCH
    LDA #17 : JSR OSWRCH
    LDA #3                         \ white, or yellow if selected
    LDX cnt2 : CPX job : BNE st4
    LDA #2
.st4
    JSR OSWRCH
    LDX cnt2
    LDA jnamelo,X : PHA : LDA jnamehi,X : TAY : PLA : TAX
    JSR prstr
    LDX cnt2 : LDA jobcnt,X : JSR print2
    INC cnt2 : LDA cnt2 : CMP #NJOBS : BNE st3
    RTS

\ print A (0-99) as two digits
.print2
    LDY #&2F
    SEC
.pr1
    INY
    SBC #10 : BCS pr1
    ADC #&3A
    PHA
    TYA : JSR OSWRCH
    PLA : JMP OSWRCH

\ print bytes at X(lo) Y(hi) until &FF (VDU strings contain zeros)
.prstr
    STX sptr : STY sptr+1
    LDY #0
.ps1
    LDA (sptr),Y
    CMP #&FF : BEQ ps2
    JSR OSWRCH
    INY : BNE ps1
    INC sptr+1                     \ strings may be longer than 256 bytes
    JMP ps1
.ps2
    RTS

\ ---------------- table setup ----------------
.maketables
    \ start address of every pixel row
    LDA #&00 : STA ptr
    LDA #&30 : STA ptr+1
    LDY #0
.mt1
    LDA ptr : STA rowlo,Y
    LDA ptr+1 : STA rowhi,Y
    INC ptr
    TYA : AND #7 : CMP #7 : BNE mt2
    CLC                            \ next character row: +640-8
    LDA ptr : ADC #&78 : STA ptr
    LDA ptr+1 : ADC #&02 : STA ptr+1
.mt2
    INY : BNE mt1

    \ byte column offsets (x * 8)
    LDA #0 : STA tmp : STA tmp2
    LDX #0
.mt3
    LDA tmp : STA collo,X
    LDA tmp2 : STA colhi,X
    CLC : LDA tmp : ADC #8 : STA tmp
    BCC mt4
    INC tmp2
.mt4
    INX : CPX #80 : BNE mt3

    \ masks: both colour bits of every pixel that is not colour 0
    LDX #0
.mt5
    TXA : LSR A : LSR A : LSR A : LSR A : STA tmp
    TXA : ORA tmp : AND #&0F : STA tmp
    ASL A : ASL A : ASL A : ASL A : ORA tmp
    STA MASKTAB,X
    INX : BNE mt5

    RTS

\ ================================================================
\ DATA
\ ================================================================

.initvdu
    EQUB 22,1                      \ MODE 1, default palette
    EQUB 23,1,0,0,0,0,0,0,0,0      \ hide the cursor
    EQUB &FF

\ panel strings (OS text)
.pa1  EQUB 17,1, 31,0,29 : EQUS "LEVEL " : EQUB 17,3, &FF
.pa2  EQUB 17,1 : EQUS " OUT " : EQUB 17,3, &FF
.pa3  EQUB 17,1 : EQUS " HOME " : EQUB 17,3, &FF
.pa4  EQUB 17,1 : EQUS " LOST " : EQUB 17,3, &FF
.pa5  EQUB 17,1 : EQUS " NEED " : EQUB 17,3, &FF
.jobx EQUB 0, 20, 0, 20
.joby EQUB 30, 30, 31, 31

\ Mode 7 title page (solid mosaic blocks use 127, as 255 ends the string)
.title7
    EQUB 22,7,23,1,0,0,0,0,0,0,0,0,31,0,1,132
    EQUB 157,131,141,32,32,32,32,32,32,32,84,32,82,32,85,32
    EQUB 78,32,68,32,76,32,69,32,82,32,83,31,0,2,132,157
    EQUB 131,141,32,32,32,32,32,32,32,84,32,82,32,85,32,78
    EQUB 32,68,32,76,32,69,32,82,32,83,31,18,4,147,170,165
    EQUB 31,18,5,145,235,183,31,18,6,147,182,233,31,0,7,134
    EQUB 76,101,97,100,32,116,104,101,32,84,114,117,110,100,108,101
    EQUB 114,115,32,102,114,111,109,32,116,104,101,32,104,97,116,99
    EQUB 104,31,0,8,134,116,111,32,116,104,101,32,101,120,105,116
    EQUB 46,32,71,105,118,101,32,116,104,101,109,32,106,111,98,115
    EQUB 32,116,111,32,104,101,108,112,46,31,0,10,131,90,32,88
    EQUB 32,58,32,47,32,111,114,32,97,114,114,111,119,115,32,135
    EQUB 109,111,118,101,32,116,104,101,32,112,111,105,110,116,101,114
    EQUB 31,0,11,131,49,32,50,32,51,32,52,32,32,32,32,32
    EQUB 32,32,32,32,32,32,135,99,104,111,111,115,101,32,97,32
    EQUB 106,111,98,31,0,12,131,83,80,65,67,69,32,111,114,32
    EQUB 82,69,84,85,82,78,32,32,32,135,103,105,118,101,32,116
    EQUB 104,101,32,106,111,98,31,0,13,131,81,32,32,32,32,32
    EQUB 32,32,32,32,32,32,32,32,32,32,32,32,135,103,105,118
    EQUB 101,32,117,112,32,116,104,101,32,108,101,118,101,108,31,0
    EQUB 15,130,49,32,83,84,79,80,45,83,73,71,78,32,32,32
    EQUB 135,116,117,114,110,115,32,116,104,101,32,111,116,104,101,114
    EQUB 115,32,98,97,99,107,31,0,16,130,50,32,84,85,78,78
    EQUB 69,76,76,69,82,32,32,32,135,100,105,103,115,32,115,116
    EQUB 114,97,105,103,104,116,32,100,111,119,110,31,0,17,130,51
    EQUB 32,80,76,65,78,75,45,76,65,89,69,82,32,135,98,117
    EQUB 105,108,100,115,32,97,32,114,97,109,112,32,117,112,119,97
    EQUB 114,100,115,31,0,18,130,52,32,85,77,66,82,69,76,76
    EQUB 65,32,32,32,32,135,102,108,111,97,116,115,32,100,111,119
    EQUB 110,32,115,97,102,101,108,121,31,0,20,133,83,97,118,101
    EQUB 32,101,110,111,117,103,104,32,84,114,117,110,100,108,101,114
    EQUB 115,32,111,110,32,97,108,108,32,49,48,32,108,101,118,101
    EQUB 108,115,46,31,0,22,131,136,32,32,32,32,32,32,32,32
    EQUB 80,82,69,83,83,32,82,69,84,85,82,78,32,84,79,32
    EQUB 83,84,65,82,84,255

.msglev   EQUB 17,2, 31,16,8 : EQUS "LEVEL " : EQUB &FF
.msgneed  EQUB 17,3, 31,13,14 : EQUS "SAVE " : EQUB &FF
.msgof    EQUS " OF 20" : EQUB &FF
.msgspace EQUB 17,2, 31,14,20 : EQUS "PRESS SPACE" : EQUB &FF
.msgwin   EQUB 17,2, 31,15,12 : EQUS "WELL DONE!" : EQUB &FF
.msgfail  EQUB 17,1, 31,15,12 : EQUS "NOT ENOUGH" : EQUB &FF
.msgall   EQUB 17,3, 31,12,14 : EQUS "ALL LEVELS DONE" : EQUB &FF
.msgspace2 EQUB 17,2, 31,14,16 : EQUS "PRESS SPACE" : EQUB 17,3, &FF

.jnamelo EQUB LO(jn0), LO(jn1), LO(jn2), LO(jn3)
.jnamehi EQUB HI(jn0), HI(jn1), HI(jn2), HI(jn3)
.jn0 EQUS "1 STOP " : EQUB &FF
.jn1 EQUS "2 DIG " : EQUB &FF
.jn2 EQUS "3 PLANK " : EQUB &FF
.jn3 EQUS "4 UMBRELLA " : EQUB &FF

\ Trundler sprites: little miners, 8 pixels x 6 rows (2 bytes x 6).
\ Yellow hard hat (peak shows the way he faces), white face, red
\ overalls, yellow boots. Colour 0 pixels are see-through.
.sprlo  EQUB LO(spr0),LO(spr1),LO(spr2),LO(spr3),LO(spr4),LO(spr5),LO(spr6),LO(spr7),LO(spr8),LO(spr9),LO(spr10),LO(spr11),LO(spr12),LO(spr13)
.sprhi  EQUB HI(spr0),HI(spr1),HI(spr2),HI(spr3),HI(spr4),HI(spr5),HI(spr6),HI(spr7),HI(spr8),HI(spr9),HI(spr10),HI(spr11),HI(spr12),HI(spr13)
.spr0   EQUB &30,&C0,&70,&F0,&33,&44,&07,&2E,&03,&0C,&40,&20   \ walk right 1
.spr1   EQUB &30,&C0,&70,&F0,&33,&44,&03,&0C,&03,&0C,&10,&80   \ walk right 2
.spr2   EQUB &30,&C0,&70,&F0,&33,&44,&47,&0E,&03,&0C,&40,&20   \ walk right 3
.spr3   EQUB &30,&C0,&70,&F0,&33,&44,&03,&0C,&03,&0C,&10,&80   \ walk right 4
.spr4   EQUB &30,&C0,&F0,&E0,&22,&CC,&47,&0E,&03,&0C,&40,&20   \ walk left 1
.spr5   EQUB &30,&C0,&F0,&E0,&22,&CC,&03,&0C,&03,&0C,&10,&80   \ walk left 2
.spr6   EQUB &30,&C0,&F0,&E0,&22,&CC,&07,&2E,&03,&0C,&40,&20   \ walk left 3
.spr7   EQUB &30,&C0,&F0,&E0,&22,&CC,&03,&0C,&03,&0C,&10,&80   \ walk left 4
.spr8   EQUB &B8,&D1,&38,&C1,&37,&CE,&03,&0C,&03,&0C,&40,&20   \ stop-sign: hands up
.spr9   EQUB &30,&C0,&70,&E0,&33,&CC,&0F,&0F,&03,&0C,&DC,&B3   \ tunneller: spade out
.spr10  EQUB &00,&00,&30,&C0,&70,&E0,&33,&CC,&0F,&0F,&33,&CC   \ tunneller: spade down
.spr11  EQUB &30,&C0,&70,&F0,&33,&44,&03,&7F,&03,&0C,&40,&20   \ plank-layer right
.spr12  EQUB &30,&C0,&F0,&E0,&22,&CC,&EF,&0C,&03,&0C,&40,&20   \ plank-layer left
.spr13  EQUB &FF,&FF,&98,&91,&11,&88,&03,&0C,&03,&0C,&20,&40   \ under an umbrella

\ ---------------- levels ----------------
\ Header: entrance x, entrance y, exit x, exit floor row, number to save,
\         stop-signs, tunnellers, (2 spare job counts)
\ Then rectangles: x, y, width, height, pattern A, pattern B ... &FF
\ Byte patterns (Mode 1): earth is a red/black and black/yellow dither (&0A, &50)
\ that blends to brown on a CRT; &F0 is solid yellow stone; planks are red &0F.
.levlo  EQUB LO(level1),LO(level2),LO(level3),LO(level4),LO(level5),LO(level6),LO(level7),LO(level8),LO(level9),LO(level10)
.levhi  EQUB HI(level1),HI(level2),HI(level3),HI(level4),HI(level5),HI(level6),HI(level7),HI(level8),HI(level9),HI(level10)
.namelo EQUB LO(name1),LO(name2),LO(name3),LO(name4),LO(name5),LO(name6),LO(name7),LO(name8),LO(name9),LO(name10)
.namehi EQUB HI(name1),HI(name2),HI(name3),HI(name4),HI(name5),HI(name6),HI(name7),HI(name8),HI(name9),HI(name10)
.name1  EQUB 31,14,10 : EQUS "FIRST STEPS" : EQUB &FF
.name2  EQUB 31,16,10 : EQUS "DIG DEEP" : EQUB &FF
.name3  EQUB 31,14,10 : EQUS "MIND THE GAP" : EQUB &FF
.name4  EQUB 31,13,10 : EQUS "OVER AND UNDER" : EQUB &FF
.name5  EQUB 31,15,10 : EQUS "BROLLY DAY" : EQUB &FF
.name6  EQUB 31,14,10 : EQUS "STONY GROUND" : EQUB &FF
.name7  EQUB 31,15,10 : EQUS "WALL AHEAD" : EQUB &FF
.name8  EQUB 31,12,10 : EQUS "TWO FLOORS DOWN" : EQUB &FF
.name9  EQUB 31,15,10 : EQUS "TWO WALLS" : EQUB &FF
.name10 EQUB 31,15,10 : EQUS "LAST STAND" : EQUB &FF

.level1
    EQUB 10, 32, 50, 196, 15, 2, 2, 0, 0
    EQUB  4,  90, 37, 12, &0A, &50   \ upper ledge
    EQUB 30, 140, 47, 14, &0A, &50   \ middle shelf
    EQUB 70, 110,  4, 30, &F0, &F0   \ stone wall that turns them back
    EQUB  0, 196, 62, 16, &0A, &50   \ ground floor
    EQUB 16, 193,  3,  3, &0A, &50   \ small bump to climb
    EQUB &FF

.level2
    EQUB 6, 40, 10, 160, 15, 2, 3, 0, 0   \ (job counts: stop, dig, plank, umbrella)
    EQUB  0, 100, 60, 16, &0A, &50   \ upper floor, ends at a sheer drop
    EQUB  0, 160, 56, 14, &0A, &50   \ lower floor with the exit
    EQUB 50, 130,  4, 30, &F0, &F0   \ stone wall on the lower floor
    EQUB &FF

.level3
    EQUB 6, 100, 66, 150, 15, 1, 0, 2, 0
    EQUB  0, 150, 31, 16, &0A, &50   \ near side
    EQUB 42, 150, 38, 16, &0A, &50   \ far side with the exit
    EQUB &FF

.level4
    EQUB 6, 40, 70, 140, 12, 1, 2, 2, 0
    EQUB  0,  80, 80, 16, &0A, &50   \ roof floor, wall to wall
    EQUB  0, 140, 41, 16, &0A, &50   \ middle floor
    EQUB 51, 140, 29, 16, &0A, &50   \ far floor with the exit
    EQUB &FF

.level5
    EQUB 6, 20, 60, 200, 10, 1, 0, 0, 12
    EQUB  0,  60, 41, 12, &0A, &50   \ high ledge
    EQUB  0, 200, 80, 16, &0A, &50   \ valley floor far below
    EQUB &FF

.level6
    EQUB 6, 50, 10, 150, 18, 0, 2, 0, 0
    EQUB  0,  90, 40, 14, &F0, &F0   \ stone half: digging won't work here
    EQUB 40,  90, 40, 14, &0A, &50   \ earth half
    EQUB  0, 150, 80, 14, &0A, &50   \ lower floor with the exit
    EQUB &FF

.level7
    EQUB 6, 120, 66, 170, 16, 1, 0, 2, 0
    EQUB  0, 170, 80, 16, &0A, &50   \ floor
    EQUB 40, 156,  4, 14, &F0, &F0   \ stone wall, too high to climb
    EQUB &FF

.level8
    EQUB 6, 20, 66, 170, 14, 2, 3, 0, 0
    EQUB  0,  50, 51, 12, &0A, &50   \ top floor, ends at a long drop
    EQUB  0, 110, 56, 12, &0A, &50   \ middle floor, a dead end
    EQUB 52,  85,  4, 25, &F0, &F0   \ stone wall closing it off
    EQUB  0, 170, 80, 16, &0A, &50   \ bottom floor with the exit
    EQUB &FF

.level9
    EQUB 6, 150, 70, 200, 15, 1, 0, 2, 0
    EQUB  0, 200, 80, 16, &0A, &50   \ floor
    EQUB 25, 186,  3, 14, &F0, &F0   \ first wall
    EQUB 55, 186,  3, 14, &F0, &F0   \ second wall
    EQUB &FF

.level10
    EQUB 6, 20, 70, 120, 12, 1, 1, 1, 2
    EQUB  0,  60, 80, 12, &0A, &50   \ roof, wall to wall
    EQUB 12, 120, 29, 12, &0A, &50   \ island with drops on both sides
    EQUB 53, 120, 27, 12, &0A, &50   \ far side with the exit
    EQUB &FF

.endcode

\ ---------------- uninitialised workspace ----------------
.tx       SKIP MAXT
.ty       SKIP MAXT
.tdir     SKIP MAXT
.tstate   SKIP MAXT
.tfall    SKIP MAXT
.tdrawn   SKIP MAXT
.tcount   SKIP MAXT
.tfloat   SKIP MAXT
.dx       SKIP MAXT          \ where each sprite is drawn now
.dy       SKIP MAXT
.dspr     SKIP MAXT
.dcurx    SKIP 1
.dcury    SKIP 1
.curdrawn SKIP 1
.cnt2     SKIP 1
.order    SKIP MAXT          \ slots, top of screen first
.skey     SKIP MAXT
.rk       SKIP 1
.ii       SKIP 1
.ij       SKIP 1
.icur     SKIP 1
.ikey     SKIP 1
.lx       SKIP 1
.lcol     SKIP 1
.gr       SKIP 1
.gbits    SKIP 1
.chblk    SKIP 9
.solidfill SKIP 1
.rectlo   SKIP 1
.recthi   SKIP 1
.twcov    SKIP 1
.twv      SKIP 1
.ovl      SKIP MAXT          \ 1 = touches another Trundler
.bxl      SKIP MAXT          \ box covering old and new position
.bxr      SKIP MAXT
.byt      SKIP MAXT
.byb      SKIP MAXT
.drawlist SKIP MAXT          \ slots in the order they were drawn
.prevlist SKIP MAXT
.ndrawn   SKIP 1
.nprev    SKIP 1
.curhit   SKIP 1
.grp      SKIP MAXT
.gdone    SKIP MAXT
.curgrp   SKIP 1
.gk       SKIP 1
.gold     SKIP 1
.gnew     SKIP 1
.pcl      SKIP 1
.pcr      SKIP 1
.pct      SKIP 1
.pcb      SKIP 1
.ly       SKIP 1
.spawned  SKIP 1
.saved    SKIP 1
.lost     SKIP 1
.stimer   SKIP 1
.dirty    SKIP 1
.lev      SKIP 1
.entx     SKIP 1
.enty     SKIP 1
.exitx    SKIP 1
.exitfl   SKIP 1
.need     SKIP 1
.jobcnt   SKIP 4
.job      SKIP 1
.curx     SKIP 1
.cury     SKIP 1
.lastfire SKIP 1
.giveup   SKIP 1
.wsend

SAVE "TRUNDLE", start, endcode, start

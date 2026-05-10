; Branch validation example:
; BRA 4 skips STA 0 and LDA $9.
; GP[1] should receive the original D0 value, 5.

LDA $5
BRA 4
STA 0
LDA $9
STA 1
HALT

; Guide-style example:
; D0 = 3 + 2 = 5
; GP[0] = 5
; D0 = D0 * GP[0] = 25
; GP[1] = 25

LDA $3
ADD $2
STA 0
MUL 0
STA 1
HALT

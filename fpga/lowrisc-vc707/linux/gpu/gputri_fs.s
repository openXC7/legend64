	lda r10, 16
	lda r11, 17
	lda r12, 18
	fmul.s r16, r0, r10
	fmadd.s r16, r1, r11, r16
	fmadd.s r16, r2, r12, r16
	lda r10, 20
	lda r11, 21
	lda r12, 22
	fmul.s r17, r0, r10
	fmadd.s r17, r1, r11, r17
	fmadd.s r17, r2, r12, r17
	lda r10, 24
	lda r11, 25
	lda r12, 26
	fmul.s r18, r0, r10
	fmadd.s r18, r1, r11, r18
	fmadd.s r18, r2, r12, r18
	lda r10, 28
	lda r11, 29
	lda r12, 30
	fmul.s r19, r0, r10
	fmadd.s r19, r1, r11, r19
	fmadd.s r19, r2, r12, r19
	exp r16, 0x100
	exp r17, 0x101
	exp r18, 0x102
	exp r19, 0x103
	end

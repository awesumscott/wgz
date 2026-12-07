; entry main (compute)
define void @main() {
bb0:
  %0 = and i32 0, 0
  %1 = or i32 0, 0
  %2 = xor i32 0, 0
  %3 = and i32 0, 0
  %4 = or i32 0, 0
  %5 = xor i32 0, 0
  %6 = xor i32 0, 0
  %7 = xor i32 0, 0
  %8 = xor i32 0, 0
  %9 = and i32 0, 0
  %10 = and i32 0, 0
  %11 = and i1 false, false
  %12 = or i1 false, false
  %13 = and i1 false, false
  %14 = and i1 false, false
  %15 = or i1 false, false
  %16 = or i1 false, false
  %17 = and i32 0, 31
  %18 = shl i32 0, %17
  %19 = and i32 0, 31
  %20 = ashr i32 0, %19
  %21 = and i32 0, 31
  %22 = shl i32 0, %21
  %23 = and i32 0, 31
  %24 = lshr i32 0, %23
  %25 = and i32 0, 31
  %26 = and i32 0, 31
  %27 = ashr i32 0, %25
  %28 = ashr i32 0, %26
  %29 = and i32 0, 31
  %30 = and i32 0, 31
  %31 = shl i32 0, %29
  %32 = shl i32 0, %30
  %33 = shl i32 0, 4
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!13}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!0, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @main
!12 = !"main"
!13 = !{!11, !12, null, null, !10}

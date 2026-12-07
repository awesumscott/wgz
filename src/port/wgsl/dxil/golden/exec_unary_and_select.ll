; entry main (compute)
define void @main() {
bb0:
  %0 = sub i32 0, 0
  %1 = fsub float -0, 0
  %2 = fsub float -0, 0
  %3 = fsub float -0, 0
  %4 = fsub float -0, 0
  %5 = sub i32 0, 0
  %6 = sub i32 0, 0
  %7 = xor i1 false, true
  %8 = xor i1 false, true
  %9 = xor i1 false, true
  %10 = xor i32 0, -1
  %11 = xor i32 0, -1
  %12 = xor i32 0, -1
  %13 = xor i32 0, -1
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

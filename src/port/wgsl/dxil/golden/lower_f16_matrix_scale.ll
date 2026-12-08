; entry main (compute)
define void @main() {
bb0:
  %0 = fmul half 0, 0
  %1 = fmul half 0, 0
  %2 = fmul half 0, 0
  %3 = fmul half 0, 0
  %4 = fmul half 0, 0
  %5 = fmul half 0, 0
  %6 = fmul half 0, 0
  %7 = fmul half 0, 0
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!15}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 0
!9 = i64 8388640
!10 = i32 4
!11 = !{!0, !0, !0}
!12 = !{!8, !9, !10, !11}
!13 = void ()* @main
!14 = !"main"
!15 = !{!13, !14, null, null, !12}

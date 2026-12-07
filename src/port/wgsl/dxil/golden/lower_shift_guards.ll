; entry main (compute)
define void @main() {
bb0:
  %0 = and i32 0, 31
  %1 = shl i32 0, %0
  %2 = and i32 0, 31
  %3 = ashr i32 0, %2
  %4 = and i32 0, 31
  %5 = and i32 0, 31
  %6 = shl i32 0, %4
  %7 = shl i32 0, %5
  %8 = shl i32 0, 3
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

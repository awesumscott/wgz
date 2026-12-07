; entry main (compute)
define void @main() {
bb0:
  %0 = icmp sgt i32 0, 0
  br i1 %0, label bb1, label bb2
bb1:
  %1 = icmp sgt i32 0, 0
  br label bb2
bb2:
  %2 = phi i1 [ %0, bb0 ], [ %1, bb1 ]
  %3 = icmp slt i32 0, 0
  %4 = xor i1 %3, true
  br i1 %4, label bb3, label bb6
bb3:
  %5 = icmp slt i32 0, 0
  br i1 %5, label bb4, label bb5
bb4:
  %6 = icmp ne i32 0, 0
  br label bb5
bb5:
  %7 = phi i1 [ %5, bb3 ], [ %6, bb4 ]
  br label bb6
bb6:
  %8 = phi i1 [ %3, bb2 ], [ %7, bb5 ]
  %9 = xor i1 %2, true
  br i1 %9, label bb7, label bb8
bb7:
  br label bb8
bb8:
  %10 = phi i1 [ %2, bb6 ], [ %8, bb7 ]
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

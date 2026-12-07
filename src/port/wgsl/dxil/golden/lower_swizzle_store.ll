; entry main (compute)
define void @main() {
bb0:
  %0 = fmul float 4, 0.5
  %1 = fadd float 1, 1
  %2 = fadd float %0, %1
  %3 = fadd float 2, %1
  %4 = fadd float %1, 2
  %5 = fadd float 4, 2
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

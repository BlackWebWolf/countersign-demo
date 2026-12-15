variable "out_dir" {
  description = "Absolute directory local_file writes to. The pipeline sets TF_VAR_out_dir so the seeded state and the plan see the same file."
  type        = string
}

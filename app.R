## app.R
##
## Small Shiny browser for the bake-off results: pick a title, see its
## observed histogram with all four model fits overlaid, and the underlying
## parameter/AIC/BIC table. Run with shiny::runApp() from the project root,
## or click "Run App" in RStudio.
##
## Requires the pipeline to have already been run (data/processed/*.rds and
## *.csv from scripts 01-04) -- this app only visualises existing results,
## it doesn't fit anything itself.

library(shiny)
library(tidyverse)
source("R/03_fit_models.R")
source("R/05_visualise.R")

bakeoff_data <- load_bakeoff_data()

title_choices <- bakeoff_data$titles |>
  arrange(desc(numVotes)) |>
  mutate(label = paste0(primaryTitle, " (", startYear, ") -- ",
                         scales::comma(numVotes), " votes")) |>
  select(label, tconst) |>
  deframe()

ui <- fluidPage(
  titlePanel("IMDb rating-shape bake-off: title browser"),
  sidebarLayout(
    sidebarPanel(
      selectizeInput(
        "tconst", "Title",
        choices = title_choices,
        selected = title_choices[1],
        options = list(placeholder = "Type to search...")
      ),
      checkboxGroupInput(
        "models", "Models to show",
        choices = c("M0", "M1", "M2", "M3"),
        selected = c("M0", "M1", "M2", "M3")
      ),
      helpText(
        "M0: smooth Beta-Binomial only.  M1: CUB feeling+uncertainty.  ",
        "M2: smooth + free inflation at 1/10.  M3: smooth + inflation ",
        "linked to the smooth mean (self-referential extremity)."
      ),
      width = 3
    ),
    mainPanel(
      plotOutput("fit_plot", height = "450px"),
      tableOutput("param_table"),
      width = 9
    )
  )
)

server <- function(input, output, session) {

  output$fit_plot <- renderPlot({
    req(input$tconst, input$models)
    plot_title_fit(
      input$tconst,
      bakeoff_data$fits,
      bakeoff_data$histograms,
      bakeoff_data$titles,
      models = input$models
    )
  })

  output$param_table <- renderTable({
    req(input$tconst)
    title_param_table(input$tconst, bakeoff_data$fits) |>
      rename(`log-lik` = loglik)
  })
}

shinyApp(ui, server)
